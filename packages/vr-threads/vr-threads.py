"""What holds VRChat up: vr-threads record DIR | vr-threads report [FILE]

record follows VRChat.exe while VR runs and writes one JSON line per 5 s to
DIR/last-threads.jsonl (the session before is .old). It only reads the counters
under /proc that top reads, so nothing touches the game, and the GPU's load from
the driver (NVML).
"""
import collections
import ctypes
import json
import os
import sys
import time

GAME = "VRChat.exe"
HZ = 20
SPAN = 5
MAX_BYTES = 64 << 20
WORKER = "Job.Worker"


def read(path):
    try:
        with open(path) as f:
            return f.read()
    except OSError:
        return ""


def find_game():
    best = (0, None)
    for pid in filter(str.isdigit, os.listdir("/proc")):
        if read(f"/proc/{pid}/comm").strip() == GAME:
            pages = int((read(f"/proc/{pid}/statm") or "0 0").split()[1])
            best = max(best, (pages, pid))
    return best[1]


def threads(pid):
    """tid -> (name, ns on a CPU, ns ready but waiting for one)"""
    out = {}
    try:
        tids = os.listdir(f"/proc/{pid}/task")
    except OSError:
        return out
    for tid in tids:
        s = read(f"/proc/{pid}/task/{tid}/schedstat").split()
        if len(s) == 3:
            name = read(f"/proc/{pid}/task/{tid}/comm").strip()
            out[tid] = (name, int(s[0]), int(s[1]))
    return out


def state(pid, tid):
    s = read(f"/proc/{pid}/task/{tid}/stat")
    return s[s.rindex(")") + 2] if ")" in s else "?"


def faults(pid):
    s = read(f"/proc/{pid}/stat")
    return int(s[s.rindex(")") + 2:].split()[9]) if ")" in s else 0


def memory(pid):
    out = {}
    for line in read(f"/proc/{pid}/status").splitlines():
        k, _, v = line.partition(":")
        if k in ("VmRSS", "VmSwap"):
            out[k] = int(v.split()[0]) >> 10
    return out


def huge_blocks():
    """Free 2 MB blocks: how fragmented memory is."""
    n = 0
    for line in read("/proc/buddyinfo").splitlines():
        f = line.split()[4:]
        n += sum(int(c) << i for i, c in enumerate(f[9:]))
    return n


def game_mhz(pid):
    """Clock of the fastest CPU the game may use, where its main thread most likely is."""
    try:
        cpus = os.sched_getaffinity(int(pid))
    except OSError:
        return 0
    clocks = [read(f"/sys/devices/system/cpu/cpu{c}/cpufreq/scaling_cur_freq") for c in cpus]
    return max((int(c) // 1000 for c in clocks if c.strip()), default=0)


def busy():
    """All-CPU jiffies per CPU actually spent working."""
    out = {}
    for line in read("/proc/stat").splitlines():
        f = line.split()
        if f[0].startswith("cpu") and f[0] != "cpu":
            out[f[0][3:]] = sum(int(f[i]) for i in (1, 2, 3, 6, 7))
    return out


class Sample(ctypes.Structure):
    _fields_ = [("t", ctypes.c_ulonglong), ("value", ctypes.c_ulonglong)]


class ProcessSample(ctypes.Structure):
    _fields_ = [("pid", ctypes.c_uint), ("t", ctypes.c_ulonglong)] + [
        (k, ctypes.c_uint) for k in ("sm", "mem", "enc", "dec")]


class Gpu:
    """GPU load since the last read. The driver samples it by itself, five times a
    second, so this asks once per SPAN. The library stays open: starting a GPU
    program such as nvidia-smi each time would freeze the headset (docs/vr.md)."""
    LIB = "/run/opengl-driver/lib/libnvidia-ml.so.1"

    def __init__(self):
        self.nvml = None
        self.last = int(time.time() * 1e6)
        try:
            nvml = ctypes.CDLL(self.LIB)
            self.dev = ctypes.c_void_p()
            if nvml.nvmlInit_v2() == 0 and nvml.nvmlDeviceGetHandleByIndex_v2(0, ctypes.byref(self.dev)) == 0:
                self.nvml = nvml
        except (OSError, AttributeError) as e:
            print("no GPU load:", e, file=sys.stderr)

    def samples(self, kind):
        n, value_type = ctypes.c_uint(0), ctypes.c_int()
        args = (self.dev, kind, ctypes.c_ulonglong(self.last), ctypes.byref(value_type), ctypes.byref(n))
        if self.nvml.nvmlDeviceGetSamples(*args, None) or not n.value:
            return []
        buf = (Sample * n.value)()
        if self.nvml.nvmlDeviceGetSamples(*args, buf):
            return []
        return [s.value & 0xFFFFFFFF for s in buf[:n.value] if s.t > self.last]

    def processes(self):
        """name -> its part of the load"""
        n = ctypes.c_uint(0)
        since = ctypes.c_ulonglong(self.last)
        self.nvml.nvmlDeviceGetProcessUtilization(self.dev, None, ctypes.byref(n), since)
        buf = (ProcessSample * max(1, n.value))()
        out = collections.Counter()
        if n.value and self.nvml.nvmlDeviceGetProcessUtilization(self.dev, buf, ctypes.byref(n), since) == 0:
            by_pid = collections.defaultdict(list)
            for s in buf[:n.value]:
                by_pid[s.pid].append(s.sm)
            for pid, v in by_pid.items():
                out[read(f"/proc/{pid}/comm").strip() or "?"] += sum(v) / len(v)
        return {k: round(v) for k, v in out.most_common(5) if v >= 0.5}

    def read(self):
        if not self.nvml:
            return None
        now = int(time.time() * 1e6)
        load, power = self.samples(1), self.samples(0)
        clock, temp, limits = ctypes.c_uint(), ctypes.c_uint(), ctypes.c_ulonglong()
        self.nvml.nvmlDeviceGetClockInfo(self.dev, 0, ctypes.byref(clock))
        self.nvml.nvmlDeviceGetTemperature(self.dev, 0, ctypes.byref(temp))
        self.nvml.nvmlDeviceGetCurrentClocksThrottleReasons(self.dev, ctypes.byref(limits))
        out = {"load": load, "W": round(sum(power) / len(power) / 1000) if power else None,
               "MHz": clock.value, "C": temp.value, "limits": limits.value, "use": self.processes()}
        self.last = now
        return out


def record(directory):
    os.makedirs(directory, exist_ok=True)
    path = os.path.join(directory, "last-threads.jsonl")
    pid = None
    while not pid:
        time.sleep(3)
        pid = find_game()
    if os.path.exists(path):
        os.replace(path, path + ".old")
    with open(path, "w", buffering=1) as out:
        gpu = Gpu()
        prev, pf, pb, t0 = threads(pid), faults(pid), busy(), time.monotonic()
        while prev and out.tell() < MAX_BYTES:
            gfx = [t for t, v in prev.items() if v[0].startswith("UnityGfxDevice")][:1]
            workers = [t for t, v in prev.items() if v[0].startswith(WORKER)]
            main, draw, jobs = [], [], []
            for i in range(HZ * SPAN):
                main.append(state(pid, pid))
                draw.append(state(pid, gfx[0]) if gfx else "-")
                jobs.append(format(min(15, sum(state(pid, t) == "R" for t in workers)), "x"))
                time.sleep(max(0, t0 + (i + 1) / HZ - time.monotonic()))
            now, nf, nb, t1 = threads(pid), faults(pid), busy(), time.monotonic()
            took = t1 - t0
            use, wait = collections.Counter(), collections.Counter()
            for tid, (name, run, ready) in now.items():
                _, r0, w0 = prev.get(tid, (name, 0, 0))
                name = "main" if tid == pid else name
                use[name] += (run - r0) / took / 1e7
                wait[name] += (ready - w0) / took / 1e7
            if now:
                out.write(json.dumps({
                    "t": round(time.time() - took, 2),
                    "main": "".join(main), "draw": "".join(draw), "jobs": "".join(jobs),
                    "workers": len(workers),
                    "use": {k: round(v, 1) for k, v in use.most_common(12)},
                    "wait": {k: round(v, 1) for k, v in wait.most_common(6)},
                    "main_wait": round(wait["main"], 1),
                    "faults": nf - pf, **memory(pid), "huge": huge_blocks(), "mhz": game_mhz(pid),
                    "cpu": {c: round((nb[c] - pb.get(c, 0)) / took) for c in nb},
                    "gpu": gpu.read(),
                }) + "\n")
            prev, pf, pb, t0 = now, nf, nb, time.monotonic()


def report_gpu(groups):
    rows = []
    for k in sorted(groups):
        g = [r["gpu"] for r in groups[k] if r.get("gpu")]
        load = sorted(x for r in g for x in r["load"])
        if not load:
            continue
        mean = lambda v: sum(v) / max(1, len(v))
        part = lambda name: mean([r["use"].get(name, 0) for r in g])
        rows.append(f"{time.strftime('%H:%M', time.localtime(k * 300))}"
                    f"{mean(load):7.0f}{load[int(len(load) * 0.9)]:6d}{100 * mean([x >= 95 for x in load]):6.0f} |"
                    f"{part(GAME):7.0f}{part('monado-service'):8.0f} |"
                    f"{mean([r['W'] for r in g if r['W']]):5.0f}{mean([r['MHz'] for r in g]):6.0f}{mean([r['C'] for r in g]):4.0f}")
    if rows:
        print("\nGPU load %: mean, 90th percentile, % of time at 95 or more; part of the game and Monado")
        print("start   mean   p90  full | VRChat  Monado |    W   MHz   C")
        print("\n".join(rows), end="\n\n")


def report(path):
    groups = collections.defaultdict(list)
    for line in open(path):
        try:
            r = json.loads(line)
        except ValueError:
            continue
        groups[int(r["t"] // 300)].append(r)
    print("main thread, % of time: CPU used, ready but no CPU free, disk; workers: all busy while main waits")
    print("start   cpu nocpu  disk | draw cpu | workers cpu  all-busy | faults/s  RSS GB swap MB huge P-MHz")
    for k in sorted(groups):
        g = groups[k]
        n = len(g)
        mean = lambda f: sum(map(f, g)) / n
        samples = [(m, int(j, 16), r["workers"]) for r in g for m, j in zip(r["main"], r["jobs"])]
        disk = sum(m == "D" for m, _, _ in samples) / max(1, len(samples))
        full = sum(m == "S" and w and j >= w for m, j, w in samples) / max(1, len(samples))
        named = lambda r, p: sum(v for name, v in r["use"].items() if name.startswith(p))
        print(time.strftime("%H:%M", time.localtime(k * 300)),
              f"{mean(lambda r: r['use'].get('main', 0)):6.0f}{mean(lambda r: r['main_wait']):6.1f}{100 * disk:6.1f} |"
              f"{mean(lambda r: named(r, 'UnityGfxDevice')):9.0f} |"
              f"{mean(lambda r: named(r, WORKER)):12.0f}{100 * full:9.1f}% |"
              f"{mean(lambda r: r['faults'] / SPAN):9.0f}{mean(lambda r: r.get('VmRSS', 0)) / 1024:8.1f}"
              f"{mean(lambda r: r.get('VmSwap', 0)):8.0f}{mean(lambda r: r['huge']):5.0f}"
              f"{mean(lambda r: r.get('mhz', 0)):6.0f}")
    report_gpu(groups)
    use = collections.Counter()
    n = sum(map(len, groups.values()))
    for g in groups.values():
        for r in g:
            use.update(r["use"])
    print("busiest threads, % of a core:", ", ".join(f"{k} {v / n:.0f}" for k, v in use.most_common(12)))


def main():
    state_dir = os.environ.get("XDG_STATE_HOME") or os.path.expanduser("~/.local/state")
    if len(sys.argv) == 3 and sys.argv[1] == "record":
        record(sys.argv[2])
    elif len(sys.argv) in (2, 3) and sys.argv[1] == "report":
        report(sys.argv[2] if len(sys.argv) == 3 else f"{state_dir}/monado/last-threads.jsonl")
    else:
        sys.exit(__doc__)


main()
