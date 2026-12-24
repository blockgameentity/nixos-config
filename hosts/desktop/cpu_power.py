"""OMEN 8A96: spend extra package power only on sustained, cool parallel work."""

import os
import socket
import time
from pathlib import Path

BASE = 125
# 210 W passed the parallel stress test. At 220 W the CPU began throttling.
CEILING = 210
# At 210 W, concentrating work onto ~12 threads reached TCC in under a second.
# Keep a little hysteresis between entering and leaving the top power range.
MID = 160
TURBO = 253
# At idle pump speed (1600 RPM), even 210 W can reach TCC during startup.
STARTUP = 195
RAPL = Path("/sys/class/powercap/intel-rapl:0")
PL1 = RAPL / "constraint_0_power_limit_uw"
PL2 = RAPL / "constraint_1_power_limit_uw"
THROTTLES = Path("/sys/devices/system/cpu/cpu0/thermal_throttle/package_throttle_count")
HZ = os.sysconf("SC_CLK_TCK")


def load_cap(busy):
    if busy < 10:
        return BASE
    return MID if busy < 16 else CEILING


def turbo_step(turbo, busy, watts, peak, throttled, surge=False):
    # The stock long averaging window can otherwise spend ~14 s at TCC
    # on a cold all-core start, even with PL1 still at its 125 W default.
    if surge or (
        busy >= 10 and (watts > 215 or (watts > 190 and (peak >= 80 or throttled)))
    ):
        return STARTUP
    if peak < 76 and not throttled and (busy < 10 or watts < 175):
        return TURBO
    return turbo


def power_step(limit, cool, busy, watts, peak, throttled, fans_ok):
    """Return watts and consecutive cool samples. Negative counts delay a retry."""
    if throttled or peak >= 83:
        return BASE, -10
    if not fans_ok or busy < 10 or watts < 95:
        return BASE, min(cool + 1, 0)
    limit = min(limit, load_cap(busy))
    if peak >= 80:
        return max(BASE, limit - 10), -4
    ceiling = MID if busy < 18 else CEILING
    if peak > 76 or busy < 12 or watts < limit - 12 or limit >= ceiling:
        return limit, min(cool + 1, 0)
    cool += 1
    if cool < 2:
        return limit, cool
    return min(ceiling, limit + (15 if peak <= 70 else 5)), 0


def airflow_step(profile, quiet, busy, watts, peak, throttled=False):
    """Increase immediately, then wait for a sustained cool interval to step down."""
    if throttled or peak >= 82:
        return "hot", 0
    if profile == "hot":
        quiet = quiet + 1 if peak < 77 else 0
        return ("load", 0) if quiet >= 10 else ("hot", quiet)
    if busy >= 10 or watts >= 110 or peak >= 68:
        return "load", 0
    if profile == "load":
        # A brief desktop task should not reset the entire cooldown.
        quiet = quiet + 1 if peak < 62 and watts < 95 else max(0, quiet - 2)
        return ("base", 0) if quiet >= 25 else ("load", quiet)
    return "base", 0


def airflow_ok(profile, rpm):
    # Channel 3 is unpopulated. Check *all* intakes before increasing power.
    exhaust, pump, cpu, *intakes = rpm
    minimum = (1100, 2000, 1000) if profile == "base" else (1700, 2800, 1500)
    return (
        pump >= 1500
        and exhaust >= minimum[0]
        and cpu >= minimum[1]
        and min(intakes) >= minimum[2]
    )


def read(path):
    return int(path.read_text())


def device(pattern, label):
    (device_path,) = [
        p.parent
        for p in Path("/sys/class").glob(pattern)
        if p.read_text().strip() == label
    ]
    return device_path


def activity():
    with open("/proc/stat") as stat:
        user, nice, system, _, _, irq, softirq = map(int, stat.readline().split()[1:8])
    return time.monotonic(), user + nice + system + irq + softirq, read(THROTTLES)


def set_limit(marker, target, path=PL1, default=BASE):
    # ExecStopPost also runs after a crash or watchdog timeout.
    if target != default:
        marker.touch(exist_ok=True)
    path.write_text(str(target * 1000000))
    if read(path) != target * 1000000:
        raise RuntimeError("Power limit did not take effect")
    if target == default:
        marker.unlink()
    return target


def guard_load(limit, marker, count, turbo, wrap):
    # Check for a sudden loss of parallelism between slow firmware polls.
    # Never increase power here, even if the workload recovers immediately.
    last, ticks, _ = activity()
    watch_burst = limit == BASE and turbo == TURBO
    if watch_burst:
        energy = read(RAPL / "energy_uj")
    for _ in range(5):
        time.sleep(0.2)
        now, current, events = activity()
        busy = (current - ticks) / HZ / (now - last)
        if watch_burst:
            new_energy = read(RAPL / "energy_uj")
            watts = (new_energy - energy) % wrap / (now - last) / 1e6
            if busy >= 10 and watts > 215:
                # Wake the main loop now for a checked PL2 change and fan ramp.
                return limit, True
            energy = new_energy
        cap = BASE if events != count else load_cap(busy)
        if cap < limit:
            if read(PL1) != limit * 1000000:
                raise RuntimeError("Power limit changed externally")
            limit = set_limit(marker, cap)
        last, ticks = now, current
    return limit, False


def main():
    if (
        (RAPL / "name").read_text().strip() != "package-0"
        or (RAPL / "constraint_0_name").read_text().strip() != "long_term"
        or (RAPL / "constraint_1_name").read_text().strip() != "short_term"
    ):
        raise RuntimeError("Unexpected powercap layout")
    tcc = device("thermal/cooling_device*/type", "TCC Offset") / "cur_state"
    core = device("hwmon/hwmon*/name", "coretemp")
    fans = device("hwmon/hwmon*/name", "omen_case")
    temperatures = list(core.glob("temp*_input"))
    if (fans / "fan2_label").read_text().strip() != "Pump 2" or read(
        core / "temp1_crit"
    ) != 100000:
        raise RuntimeError("Unexpected cooling hardware")
    wrap = read(RAPL / "max_energy_range_uj")
    marker = Path(os.environ["RUNTIME_DIRECTORY"]) / "raised"
    burst_marker = marker.with_name("shortened")
    turbo = TURBO
    notify = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
    notify.connect(os.environ["NOTIFY_SOCKET"].replace("@", "\0", 1))
    limit, cool = BASE, 0
    profile, quiet, changed = None, 0, 0
    last, ticks, count = activity()
    energy = read(RAPL / "energy_uj")
    notify.send(b"READY=1")
    while True:
        guarded, surge = guard_load(limit, marker, count, turbo, wrap)
        if guarded < limit:
            limit, cool = guarded, -2
        now, new_ticks, new_count = activity()
        new_energy = read(RAPL / "energy_uj")
        elapsed = now - last
        busy = (new_ticks - ticks) / HZ / elapsed
        watts = (new_energy - energy) % wrap / elapsed / 1e6
        if (
            read(tcc) < 17
            or read(RAPL / "enabled") != 1
            or read(PL2) != turbo * 1000000
            or read(PL1) != limit * 1000000
        ):
            raise RuntimeError("Thermal target or firmware power limits changed")
        peak = max(map(read, temperatures)) / 1000
        if not 5 <= peak <= 100:
            raise RuntimeError("Invalid CPU temperature")
        # Hand off from startup to sustained power once PL1 is binding.
        # Never let the sustained limit climb past a shortened PL2.
        burst = (
            turbo_step(turbo, busy, watts, peak, new_count != count, surge)
            if limit == BASE
            else TURBO
        )
        if burst != turbo:
            turbo = set_limit(burst_marker, burst, PL2, TURBO)
        desired, quiet = airflow_step(
            profile,
            quiet,
            max(busy, 10) if surge else busy,
            watts,
            peak,
            new_count != count,
        )
        rpm = [read(fans / f"fan{i}_input") for i in (1, 2, 4, 5, 6, 7)]
        fans_ok = airflow_ok(desired, rpm)
        target, cool = power_step(
            limit,
            cool,
            busy,
            watts,
            peak,
            new_count != count or elapsed > 3,
            turbo == TURBO and desired != "base" and profile == desired and fans_ok,
        )
        if target != limit:
            limit = set_limit(marker, target)
        if desired != profile or (not fans_ok and now - changed >= 10):
            (fans / "airflow").write_text(desired)
            profile, changed = desired, now
        last, ticks, energy, count = now, new_ticks, new_energy, new_count
        status = (
            f"PL1 {limit} W, PL2 {turbo} W, package {watts:.0f} W, hottest {peak:.0f} C, "
            f"busy CPUs {busy:.1f}, fans {profile}, radiator {rpm[2]} RPM"
        )
        if not fans_ok:
            status += ", low pump or fan RPM"
        notify.send(f"WATCHDOG=1\nSTATUS={status}".encode())


if __name__ == "__main__":
    main()
