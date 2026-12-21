"""Independent checks run by worker. Only probe names and health leave the service."""

import json
import os
import re
import socket
import time
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

SERVER = "desu.taile365fb.ts.net"


def get(url):
    with urllib.request.urlopen(
        urllib.request.Request(url, headers={"User-Agent": "hub-watch/1.0"}), timeout=6
    ) as response:
        return response.read(8 * 1024 * 1024).decode()


def checks(now):
    def tailnet():
        with socket.create_connection((SERVER, 22), timeout=5):
            return True

    probes = {
        "dns": lambda: socket.getaddrinfo("cache.nixos.org", 443),
        "tailnet-ssh": tailnet,
        "internet": lambda: (
            "StoreDir:" in get("https://cache.nixos.org/nix-cache-info")
        ),
        "website": lambda: get("https://desu.re"),
        "status": lambda: get("https://status.desu.re"),
        "public-cache": lambda: (
            "StoreDir:" in get("https://nix.desu.re/desu/nix-cache-info")
        ),
        "attic": lambda: (
            "StoreDir:" in get(f"http://{SERVER}:8099/desu/nix-cache-info")
        ),
        "metrics": lambda: get(f"http://{SERVER}:9100/metrics"),
    }

    def safe(name):
        try:
            return probes[name]()
        except (OSError, ValueError):
            return False

    with ThreadPoolExecutor() as pool:
        result = dict(zip(probes, pool.map(safe, probes)))
    metrics = result["metrics"] or ""
    for name in ("restic", "postgresql", "worker", "restore"):

        def metric(field, name=name):
            match = re.search(
                r"^desu_backup_" + field + r'\{backup="' + name + r'"\} (\S+)',
                metrics,
                re.MULTILINE,
            )
            return float(match[1]) if match else 0

        age = now - metric("completed_seconds")
        result[name] = metric("success") == 1 and 0 <= age < (
            8 * 86400 if name == "restore" else 36 * 3600
        )
    return {k: bool(v) for k, v in result.items()}


def update(old, results, now):
    failures = {
        k: 0 if ok else old.get("failures", {}).get(k, 0) + 1
        for k, ok in results.items()
    }
    return {
        "time": now,
        "failures": failures,
        "alerts": sorted(k for k, n in failures.items() if n >= 3),
    }


if __name__ == "__main__":
    path = Path(os.environ["RUNTIME_DIRECTORY"]) / "status.json"
    old = json.loads(path.read_text()) if path.exists() else {}
    now = int(time.time())
    status = update(old, checks(now), now)
    if status["alerts"] != old.get("alerts", []):
        print("Current failures", status["alerts"])
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(status))
    tmp.replace(path)
    prom = path.with_name("watch.prom")
    tmp.write_text(
        f"hub_watch_timestamp_seconds {now}\n"
        + "".join(
            f'hub_watch_up{{probe="{k}"}} {int(v < 3)}\n'
            for k, v in status["failures"].items()
        )
    )
    tmp.replace(prom)
