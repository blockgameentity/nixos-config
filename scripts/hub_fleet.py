"""Fleet CLI and pull agents. RPC is stdin over the existing Tailscale SSH login."""

import argparse
import base64
import concurrent.futures
import contextlib
import io
import json
import os
import re
import shutil
import sqlite3
import subprocess as sp
import sys
import tarfile
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path

CONFIG = json.loads(Path(os.environ["HUB_CONFIG"]).read_text())
ME, NODES = CONFIG["self"], CONFIG["nodes"]
HUB = CONFIG["hub"]
ROOT = Path.home() / ".local/state/hub-fleet"
MAX = 32 * 1024 * 1024
LEASE = 90
SSH = [
    "ssh",
    "-T",
    "-oBatchMode=yes",
    "-oConnectTimeout=5",
    "-oStrictHostKeyChecking=yes",
]


def run(*cmd, timeout=10):
    return sp.check_output(cmd, text=True, timeout=timeout, stderr=sp.DEVNULL).strip()


def db():
    ROOT.mkdir(mode=0o700, parents=True, exist_ok=True)
    conn = sqlite3.connect(ROOT / "jobs.db", timeout=10)
    conn.row_factory = sqlite3.Row
    conn.executescript("""
        CREATE TABLE IF NOT EXISTS hosts(name TEXT PRIMARY KEY, seen INTEGER, stats TEXT);
        CREATE TABLE IF NOT EXISTS jobs(
          id INTEGER PRIMARY KEY, created INTEGER, state TEXT, request TEXT, archive BLOB,
          node TEXT, updated INTEGER, log TEXT DEFAULT '', result INTEGER, attempt INTEGER DEFAULT 0);
        CREATE TABLE IF NOT EXISTS releases(node TEXT, revision TEXT, seen INTEGER, generation TEXT);
    """)
    return conn


def select_node(spec, hosts, busy):
    choices = {}
    for name, s in hosts.items():
        if name == HUB or name in busy or spec.get("on") not in (None, name):
            continue
        if not s["ac"] or s["ram"] < spec["ram"] or s["free"] < spec["cores"]:
            continue
        if s["gaming"] or (spec["idle"] and s["load"] > 0.5):
            continue
        if spec["fast"]:
            choices[name] = s["free"] * NODES[name]["speed"]
        else:
            choices[name] = {"worker": 3, "laptop": 2, "desktop": 1}[name]
    return max(choices, key=choices.get, default=None)


def rpc(action, **data):
    if ME == HUB:
        return handle(action, data)
    raw = sp.check_output(
        SSH + [NODES[HUB]["ssh"], "hub", "_fleet-rpc"],
        input=json.dumps([action, data]).encode(),
        timeout=40,
    )
    return json.loads(raw)


def cache_lookup(key):
    if not re.fullmatch("[a-z0-9]{32}", key):
        raise ValueError("invalid store hash")
    # Use an existing local handoff on the coordinator. Never send the token to clients.
    tokens = sorted((Path.home() / "hub-handoff").glob("*/attic.token"))
    result = {}
    for cache in ("desu", "workstations"):
        headers = {}
        if cache == "workstations":
            if not tokens:
                result[cache] = "no local handoff credential"
                continue
            headers["Authorization"] = "Bearer " + tokens[0].read_text().strip()
        url = f"http://127.0.0.1:8099/{cache}/{key}.narinfo"
        try:
            with urllib.request.urlopen(
                urllib.request.Request(url, headers=headers), timeout=4
            ) as response:
                result[cache] = (
                    "present"
                    if response.read(64).startswith(b"StorePath:")
                    else "unexpected response"
                )
        except urllib.error.HTTPError as error:
            result[cache] = "absent" if error.code == 404 else f"HTTP {error.code}"
        except OSError:
            result[cache] = "unreachable"
    return result


def handle(action, d):
    if action == "lookup":
        return cache_lookup(d["key"])
    now = int(time.time())
    with contextlib.closing(db()) as con, con:
        con.execute("BEGIN IMMEDIATE")
        con.execute(
            "UPDATE jobs SET state='lost',archive=NULL,updated=unixepoch() WHERE state='running' AND updated<?",
            (now - LEASE,),
        )
        con.execute(
            "DELETE FROM jobs WHERE state!='running' AND state!='queued' AND updated<?",
            (now - 604800,),
        )
        if action == "submit":
            spec = d["spec"]
            blob = base64.b64decode(d["archive"], validate=True)
            if len(blob) > MAX or not spec["cmd"] or spec.get("on") == HUB:
                raise ValueError("invalid project, command or node")
            if (
                con.execute(
                    "SELECT count(*) FROM jobs WHERE state='queued'"
                ).fetchone()[0]
                >= 64
            ):
                raise ValueError("queue full")
            return con.execute(
                "INSERT INTO jobs(created,state,request,archive,updated) VALUES(?,'queued',?,?,?)",
                (now, json.dumps(spec), blob, now),
            ).lastrowid
        if action == "cancel":
            return con.execute(
                "UPDATE jobs SET state='cancelled',archive=NULL,updated=? WHERE id=? AND state IN ('queued','running')",
                (now, d["id"]),
            ).rowcount
        if action == "update":
            code = d.get("result")
            state = "running" if code is None else ("done" if code == 0 else "failed")
            return con.execute(
                """UPDATE jobs SET updated=?,log=substr(log||?,-262144),state=?,result=?
              WHERE id=? AND node=? AND attempt=? AND state='running'""",
                (now, d["log"], state, code, d["id"], d["node"], d["attempt"]),
            ).rowcount
        if action == "jobs":
            if "id" in d:
                row = con.execute(
                    "SELECT state,log,result FROM jobs WHERE id=?", (d["id"],)
                ).fetchone()
                if not row:
                    raise ValueError("unknown job")
                return dict(row)
            return [
                dict(r)
                for r in con.execute(
                    "SELECT id,created,node,state,result,request FROM jobs ORDER BY id DESC LIMIT 50"
                )
            ]
        if action == "history":
            return [
                dict(r)
                for r in con.execute(
                    "SELECT * FROM releases ORDER BY rowid DESC LIMIT 40"
                )
            ]
        if action == "report":
            n, s = d["node"], d["stats"]
            if n not in NODES:
                raise ValueError("unknown agent")
            old = con.execute("SELECT stats FROM hosts WHERE name=?", (n,)).fetchone()
            if not old or json.loads(old[0])["generation"] != s["generation"]:
                con.execute(
                    "INSERT INTO releases VALUES(?,?,?,?)",
                    (n, s["rev"], now, s["generation"]),
                )
            con.execute(
                "INSERT OR REPLACE INTO hosts VALUES(?,?,?)", (n, now, json.dumps(s))
            )
        hosts = {
            r["name"]: dict(json.loads(r["stats"]), age=now - r["seen"])
            for r in con.execute("SELECT * FROM hosts")
        }
        if action == "status":
            return hosts
        if action != "report" or n == HUB or d.get("busy"):
            return None
        busy = {
            r[0] for r in con.execute("SELECT node FROM jobs WHERE state='running'")
        }
        fresh = {k: v for k, v in hosts.items() if v["age"] < 45}
        for (
            row
        ) in con.execute("""SELECT id,request,attempt FROM jobs WHERE state='queued'
                                  ORDER BY json_extract(request,'$.priority') DESC,id"""):
            spec = json.loads(row["request"])
            if select_node(spec, fresh, busy) != n:
                continue
            blob = con.execute(
                "SELECT archive FROM jobs WHERE id=?", (row["id"],)
            ).fetchone()[0]
            con.execute(
                "UPDATE jobs SET state='running',node=?,updated=?,attempt=attempt+1,archive=NULL WHERE id=?",
                (n, now, row["id"]),
            )
            return {
                "id": row["id"],
                "attempt": row["attempt"] + 1,
                "spec": spec,
                "archive": base64.b64encode(blob).decode(),
            }


def snapshot():
    files = sp.check_output(["git", "ls-files", "-z", "--cached"]).split(b"\0")
    buf = io.BytesIO()
    size = 0
    with tarfile.open(fileobj=buf, mode="w:gz", compresslevel=2) as tar:
        for raw in files:
            if not raw:
                continue
            path = Path(os.fsdecode(raw))
            if path.is_symlink() or not path.is_file():
                continue
            if not path.resolve().is_relative_to(Path.cwd()):
                raise ValueError("source escapes working directory")
            size += path.stat().st_size
            if size > 128 * 1024 * 1024:
                raise ValueError("project too large, use a subdirectory or --no-source")
            tar.add(path, recursive=False)
    if len(buf.getvalue()) > MAX:
        raise ValueError("compressed project exceeds 32 MiB")
    return base64.b64encode(buf.getvalue()).decode()


def unpack(blob, dst):
    if not blob:
        return
    total = 0
    with tarfile.open(fileobj=io.BytesIO(base64.b64decode(blob)), mode="r:gz") as tar:
        for i, m in enumerate(tar):
            total += m.size
            if (
                i >= 50000
                or total > 128 * 1024 * 1024
                or not m.isfile()
                or Path(m.name).is_absolute()
                or ".." in Path(m.name).parts
            ):
                raise ValueError("unsafe or oversized archive")
            tar.extract(m, dst, filter="data")


def stats():
    cap = json.loads(Path("/run/hub-capacity/capacity.json").read_text())
    mem = {
        k: int(v.split()[0])
        for k, v in (
            line.split(":", 1)
            for line in Path("/proc/meminfo").read_text().splitlines()
        )
    }
    disk = shutil.disk_usage("/nix")
    supplies = list(Path("/sys/class/power_supply").glob("*/online"))
    gaming = False
    gpu = "-"
    if shutil.which("nvidia-smi"):
        with contextlib.suppress(sp.SubprocessError):
            gpu = run(
                "nvidia-smi",
                "--query-gpu=utilization.gpu,memory.used,memory.total,power.draw",
                "--format=csv,noheader,nounits",
                timeout=3,
            ).splitlines()[0]
            gaming = ME == "desktop" and float(gpu.split(",")[0]) > 65
    units = ["nix-daemon", "attic-upload", "hub-capacity"]
    if ME == "worker":
        units += [
            "nix-prebuild",
            "desmonika-worker",
            "nix-cache-projects",
            "desmonika.timer",
            "worker-export.timer",
            "hub-watch.timer",
        ]
    if ME == HUB:
        units += [
            "ci-demand",
            "ci-webhook",
            "atticd",
            "worker-backup.timer",
            "fleet-restore-test.timer",
        ]
    states = sp.run(
        ["systemctl", "is-active", *units], check=False, capture_output=True, text=True
    ).stdout.splitlines()
    return {
        "load": round(os.getloadavg()[0], 1),
        "free": round(cap["sccache_free"], 2),
        "nix": round(cap["nix_free"], 2),
        "ram": mem["MemAvailable"] // 1024,
        "disk": disk.free // 2**30,
        "gpu": gpu,
        "gaming": gaming,
        "ac": ME != "laptop" or any(p.read_text().strip() == "1" for p in supplies),
        "rev": run("nixos-version", "--configuration-revision"),
        "generation": Path(os.readlink("/nix/var/nix/profiles/system")).name,
        "units": dict(zip(units, states)),
    }


def sandbox(work, cmd, network):
    # No host home, credentials, SSH sockets, GPU devices or Nix daemon socket.
    args = [
        "bwrap",
        "--unshare-all",
        "--die-with-parent",
        "--new-session",
        "--cap-drop",
        "ALL",
        "--ro-bind",
        "/nix/store",
        "/nix/store",
        "--proc",
        "/proc",
        "--dev",
        "/dev",
        "--tmpfs",
        "/tmp",
        "--dir",
        "/home/job",
        "--bind",
        str(work),
        "/work",
        "--chdir",
        "/work",
        "--clearenv",
        "--setenv",
        "HOME",
        "/home/job",
        "--setenv",
        "LANG",
        "C.UTF-8",
        "--setenv",
        "PATH",
        os.environ["HUB_JOB_PATH"],
        "--symlink",
        os.path.realpath(shutil.which("bash")),
        "/bin/sh",
        "--symlink",
        os.path.realpath(shutil.which("env")),
        "/usr/bin/env",
    ]
    if network:
        args += [
            "--share-net",
            "--ro-bind",
            "/etc/resolv.conf",
            "/etc/resolv.conf",
            "--ro-bind",
            "/etc/ssl/certs/ca-bundle.crt",
            "/etc/ssl/certs/ca-bundle.crt",
        ]
    return args + ["--", *cmd]


def execute(job):
    try:
        run_job(job)
    except (
        OSError,
        ValueError,
        sp.SubprocessError,
        tarfile.TarError,
        sqlite3.Error,
    ) as exc:
        rpc(
            "update",
            id=job["id"],
            node=ME,
            attempt=job["attempt"],
            log=str(exc),
            result=125,
        )


def run_job(job):
    spec = job["spec"]
    info = {"id": job["id"], "node": ME, "attempt": job["attempt"]}
    with tempfile.TemporaryDirectory(prefix="hub-job-") as tmp:
        work = Path(tmp) / "source"
        work.mkdir()
        unpack(job["archive"], work)
        # Bound CPU affinity and the spool; systemd also limits the agent cgroup.
        cores = sorted(os.sched_getaffinity(0))[: spec["cores"]]
        cmd = [
            "taskset",
            "-c",
            ",".join(map(str, cores)),
            *sandbox(work, spec["cmd"], spec["network"]),
        ]
        with tempfile.TemporaryFile() as log:
            proc = sp.Popen(cmd, stdout=log, stderr=sp.STDOUT, stdin=sp.DEVNULL)
            start = last = time.monotonic()
            offset = 0
            try:
                while True:
                    code = proc.poll()
                    end = log.tell()
                    chunk = os.pread(
                        log.fileno(),
                        min(end - offset, 262144),
                        max(offset, end - 262144),
                    )
                    if (
                        end > 32 * 1024 * 1024
                        or time.monotonic() - start > spec["timeout"]
                    ):
                        proc.kill()
                        proc.wait()
                        code = 124
                        chunk += b"\nTime or output limit exceeded\n"
                    try:
                        if not rpc(
                            "update",
                            **info,
                            log=chunk.decode(errors="replace"),
                            result=code,
                        ):
                            return
                        offset = end
                        last = time.monotonic()
                        if code is not None:
                            return
                    except (sp.SubprocessError, OSError):
                        if time.monotonic() - last > 60:
                            raise
                    try:
                        proc.wait(timeout=5)
                    except sp.TimeoutExpired:
                        pass
                    if code is not None:
                        time.sleep(2)
            finally:
                if proc.poll() is None:
                    proc.kill()
                proc.wait()


def agent():
    with concurrent.futures.ThreadPoolExecutor(max_workers=1) as pool:
        future = None
        next_check = 0
        while True:
            try:
                if ME in ("desktop", "laptop") and time.monotonic() >= next_check:
                    next_check = time.monotonic() + 60
                    with contextlib.suppress(OSError, sp.SubprocessError):
                        notify()
                if future and future.done():
                    future.result()
                    future = None
                job = rpc(
                    "report",
                    node=ME,
                    stats=stats(),
                    busy=bool(future and not future.done()),
                )
                if job:
                    future = pool.submit(execute, job)
            except (
                OSError,
                ValueError,
                sp.SubprocessError,
                tarfile.TarError,
                sqlite3.Error,
            ) as e:
                print(f"agent: {e}", file=sys.stderr, flush=True)
                if future and future.done():
                    future = None
            time.sleep(12)


def health():
    path = "/run/hub-watch/status.json"
    try:
        data = json.loads(
            Path(path).read_text()
            if ME == "worker"
            else run(*SSH, NODES["worker"]["ssh"], "cat", path)
        )
        if time.time() - data["time"] < 180:
            return data["alerts"]
        return ["worker monitor stale"]
    except (OSError, ValueError, sp.SubprocessError):
        return ["worker monitor unreachable"]


def notify():
    alerts = health()
    path = ROOT / "alerts"
    current = ", ".join(alerts)
    if current != (path.read_text() if path.exists() else ""):
        sp.run(
            [
                "notify-send",
                "-u",
                "critical" if alerts else "normal",
                "Fleet health",
                current or "Checks recovered",
            ],
            check=True,
            timeout=5,
        )
        path.write_text(current)


def deploy(action, *args):
    native = os.environ["HUB_NATIVE"]
    if action == "rollback" and len(args) == 1 and args[0] in NODES:
        return sp.call([native, "deploy", args[0], "--rollback"])
    if action == "history":
        for row in rpc("history"):
            print(
                time.strftime("%F %T", time.localtime(row["seen"])),
                row["node"],
                row["revision"],
                row["generation"],
            )
        return
    git = ["git", "-C", CONFIG["services"]["flake_dir"]]
    if action == "stage" and not args:
        head = run(*git, "rev-parse", "HEAD")
        for node in ("worker", HUB):
            if run(*git, "rev-parse", "HEAD") != head:
                raise ValueError("HEAD changed during rollout")
            sp.run([native, "deploy", node], check=True)
            after = time.time()
            successes = 0
            while time.time() - after < 150:
                time.sleep(15)
                s = rpc("status").get(node, {})
                required = ["nix-daemon", "hub-capacity", "attic-upload"] + (
                    ["desmonika.timer", "worker-export.timer"]
                    if node == "worker"
                    else ["ci-demand", "ci-webhook", "atticd"]
                )
                if (
                    s.get("rev") == head
                    and s["age"] < 15
                    and all(s["units"].get(u) == "active" for u in required)
                ):
                    successes += 1
                    if successes == 2:
                        break
                else:
                    successes = 0
            else:
                raise ValueError(f"{node} health gate failed, rollout stopped")
        return
    if action not in ("plan", "diff", "status") or any(n not in NODES for n in args):
        raise ValueError(
            "deploy status|plan|diff [NODE] / history / rollback NODE / stage"
        )
    hosts = rpc("status")
    for n in args or NODES:
        s = hosts.get(n)
        if not s:
            print(n, "no report")
            continue
        print(n, s["rev"], s["generation"], f"{s['age']}s ago", flush=True)
        if action != "status":
            rev = s["rev"].removesuffix("-dirty")
            if not re.fullmatch("[0-9a-f]{40}", rev):
                print("unknown revision")
                continue
            if rev != s["rev"]:
                print("dirty build, comparing base commit only", flush=True)
            sp.run(
                git
                + (
                    ["log", "--oneline", rev + "..HEAD"]
                    if action == "plan"
                    else ["diff", "--stat", rev, "HEAD"]
                ),
                check=True,
            )


def cache(action, *args):
    if action == "status":
        for name, s in rpc("status").items():
            print(
                name,
                f"{s['age']}s ago",
                "upload",
                s["units"]["attic-upload"],
                "projects",
                s["units"].get("nix-cache-projects", "-"),
            )
        return sp.call(["nix", "config", "show", "substituters"])
    if action in ("stats", "why-miss"):
        with contextlib.closing(
            sqlite3.connect(
                "file:/nix/var/nix/db/db.sqlite?mode=ro&immutable=1", uri=True
            )
        ) as conn:
            if action == "stats":
                for cache in ("desu", "workstations"):
                    count, size = conn.execute(
                        "SELECT COUNT(*),coalesce(sum(narSize),0) FROM ValidPaths WHERE sigs LIKE ?",
                        ("%" + cache + ":%",),
                    ).fetchone()
                    print(
                        cache,
                        count,
                        "local signed paths",
                        round(size / 2**30, 2),
                        "GiB",
                    )
                return
            if len(args) != 1:
                raise ValueError("cache why-miss PATH")
            path = str(Path(args[0]).resolve())
            if not re.fullmatch(r"/nix/store/[a-z0-9]{32}-[^/]+", path):
                raise ValueError("expected a store path or a result symlink")
            row = conn.execute(
                "SELECT sigs FROM ValidPaths WHERE path=?", (path,)
            ).fetchone()
            print("Local signatures", row[0] or "none" if row else "path absent")
            for name, state in rpc("lookup", key=Path(path).name[:32]).items():
                print(name, state)
            print("Checking configured substituters", flush=True)
            return (
                sp.call(["nix-store", "--realise", "--dry-run", path])
                if not row
                else sp.call(["nix", "config", "show", "substituters"])
            )
    if (
        action == "warm"
        and len(args) == 1
        and re.fullmatch(r"github:[\w.-]+/[\w.-]+", args[0])
    ):
        name = args[0][7:].lower()
        cmd = ["echo " + name + " > /run/hub-warm"]
        return sp.call(
            ["bash", "-ec", *cmd]
            if ME == "worker"
            else [*SSH, NODES["worker"]["ssh"], *cmd]
        )
    raise ValueError("cache status / stats / why-miss PATH / warm github:OWNER/REPO")


def main(action, *args):
    ROOT.mkdir(mode=0o700, parents=True, exist_ok=True)
    SSH.extend(
        [
            "-oControlMaster=auto",
            "-oControlPersist=70",
            "-oControlPath=" + str(ROOT / "ssh-%C"),
        ]
    )
    if action == "_fleet-rpc" and ME == HUB:
        op, data = json.load(sys.stdin)
        print(json.dumps(handle(op, data)))
    elif action == "_fleet-agent":
        agent()
    elif action == "health":
        alerts = health()
        print(", ".join(alerts) or "Worker checks OK")
        return int(bool(alerts))
    elif action == "top":
        while True:
            if "--watch" in args:
                print("\033[H\033[2J", end="")
            hosts = rpc("status")
            print(
                "NODE     AGE    FREE CPU   LOAD  RAM MiB  DISK GiB  REVISION      GPU %, MiB used/total, W"
            )
            for n in NODES:
                s = hosts.get(n)
                if not s:
                    print(n, "no report")
                    continue
                print(
                    f"{n:8} {s['age']:4}s {s['free']:9.1f} {s['load']:6.1f} {s['ram']:8} {s['disk']:9}  {s['rev'][:12]}  {s['gpu']}"
                )
                print("   ", " ".join(f"{u}={v}" for u, v in s["units"].items()))
            print(
                "Active jobs",
                [
                    (j["id"], j["node"], j["state"])
                    for j in rpc("jobs")
                    if j["state"] in ("queued", "running")
                ],
            )
            if "--watch" not in args:
                return
            time.sleep(10)
    elif action == "jobs":
        for j in rpc("jobs"):
            print(
                j["id"], j["state"], j["node"] or "-", json.loads(j["request"])["cmd"]
            )
    elif action == "cancel":
        return int(not rpc("cancel", id=int(args[0])))
    elif action == "logs":
        print(rpc("jobs", id=int(args[0]))["log"], end="")
    elif action == "deploy":
        return deploy(*args)
    elif action == "cache" and args:
        return cache(*args)
    elif action == "run":
        parser = argparse.ArgumentParser(prog="hub run")
        for opt in ("background", "fast", "idle", "no-source", "network", "wake"):
            parser.add_argument("--" + opt, action="store_true")
        parser.add_argument("--on", choices=sorted(set(NODES) - {HUB}))
        for key, default in (
            ("ram", 512),
            ("cores", 1),
            ("priority", 0),
            ("timeout", 3600),
        ):
            parser.add_argument("--" + key, type=int, default=default)
        parser.add_argument("cmd", nargs=argparse.REMAINDER)
        opts = vars(parser.parse_args(args))
        if opts["cmd"][:1] == ["--"]:
            opts["cmd"] = opts["cmd"][1:]
        if not opts["cmd"] or min(opts["cores"], opts["ram"], opts["timeout"]) < 1:
            parser.error("provide a command and positive resource limits")
        if opts.pop("wake"):
            if opts["on"] != "desktop":
                parser.error("--wake requires --on desktop")
            sp.run([os.environ["HUB_NATIVE"], "wake", "desktop"], check=True)
        archive = "" if opts.pop("no_source") else snapshot()
        background = opts.pop("background")
        job = rpc("submit", spec=opts, archive=archive)
        print("Job", job, flush=True)
        if not background:
            while True:
                result = rpc("jobs", id=job)
                if result["state"] not in ("queued", "running"):
                    print(result["log"], end="")
                    return result["result"] if result["result"] is not None else 1
                time.sleep(3)
    else:
        raise ValueError(
            "hub run | jobs | logs ID | cancel ID | top [--watch] | health | cache | deploy"
        )


if __name__ == "__main__":
    try:
        sys.exit(main(*sys.argv[1:]))
    except (OSError, ValueError, IndexError, sp.SubprocessError, sqlite3.Error) as exc:
        sys.exit(str(exc))
