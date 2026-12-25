"""OMEN 8A96: spend extra package power only on sustained, cool parallel work."""

import os
import socket
import time
from pathlib import Path

BASE = 125
# The 208 W parallel test stayed within 1% of the old 210 W preset.
# Leave the stock short-term limit available for lightly threaded work.
CEILING = 208
# During a mixed build at 2,300 pump RPM, the CPU reached TCC at 208 W.
# Reserve the last 8 W until the pump is fast and the CPU has recovered.
WARMUP = 200
RETRY_SECONDS = 120
RETRY_COOL_SECONDS = 15
# At 210 W, concentrating work onto ~12 threads reached TCC in under a second.
# Keep a little hysteresis between entering and leaving the top power range.
MID = 160
TURBO = 253
# At idle pump speed (1600 RPM), even 210 W can reach TCC during startup.
STARTUP = 195
TCC_TARGET = 83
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
    if throttled or peak >= TCC_TARGET:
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


# The pump is firmware controlled. Keep all five controllable fans at the
# tested Base duty across normal loads, including idle and headset use.
MIN_RPM = {
    "base": (1200, 2200, 1100),
    "balanced": (1400, 2500, 1250),
    "load": (1700, 2800, 1500),
    "hot": (1700, 2800, 1500),
}
PROFILES = tuple(MIN_RPM)


class FanCurve:
    # Each step requires sustained measured heat. A package throttle counter
    # increment can represent a sub-millisecond spike, not a second at TCC.
    # (entry temperature, hot seconds, exit temperature, cool seconds)
    STEPS = ((78, 8, 73, 30), (80, 12, 75, 15), (82, 16, 77, 10))

    def __init__(self):
        self.level = 0
        self.heat = [0.0] * len(self.STEPS)
        self.cool = 0.0
        self.last = None

    def step(self, now, peak):
        # A delayed firmware poll must not count as a long hot or cool spell.
        dt = min(now - self.last, 2.0) if self.last is not None else 0
        self.last = now
        requested = 0
        for i, (start, duration, _, _) in enumerate(self.STEPS):
            if peak >= start:
                self.heat[i] = min(duration, self.heat[i] + dt)
                if self.heat[i] >= duration:
                    requested = i + 1
            else:
                self.heat[i] = max(0.0, self.heat[i] - 2 * dt)

        if peak >= 87:
            requested = len(self.STEPS)
        if requested > self.level:
            self.level, self.cool = requested, 0
        elif self.level:
            _, _, stop, duration = self.STEPS[self.level - 1]
            self.cool = self.cool + dt if peak <= stop else 0
            if self.cool >= duration:
                self.level -= 1
                self.cool = 0
        return PROFILES[self.level]


def airflow_ok(profile, rpm):
    # Channel 3 is unpopulated. Check *all* intakes before increasing power.
    exhaust, pump, cpu, *intakes = rpm
    minimum = MIN_RPM[profile]
    return (
        pump >= 1500
        and exhaust >= minimum[0]
        and cpu >= minimum[1]
        and min(intakes) >= minimum[2]
    )


def airflow_cap(rpm):
    """Require the normal airflow floor before spending extra power."""
    if not airflow_ok("base", rpm):
        return BASE
    pump = rpm[1]
    if pump < 2000:
        return MID
    return WARMUP if pump < 2800 else CEILING


def recovery_step(cap, retry_at, now, previous_limit, peak, throttled):
    # One trip at high sustained power costs a full reset to 125 W. Some
    # builds also tripped at 200 W, so back off from the actual limit that
    # triggered the reset, even when the pump is already limiting power.
    if previous_limit > MID and (throttled or peak >= TCC_TARGET):
        cap = WARMUP if previous_limit > WARMUP else max(MID, previous_limit - 10)
        return cap, now + RETRY_SECONDS
    # Expiry alone used to retry 208 W every two minutes on a hot build.
    # Each trip to 125 W also cycled the firmware pump. Wait for the same
    # temperature headroom we use for a fast power ramp before retrying.
    if cap < CEILING and (peak > 70 or throttled):
        retry_at = max(retry_at, now + RETRY_COOL_SECONDS)
    if now >= retry_at:
        return CEILING, 0
    return cap, retry_at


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
    # At high sustained power even a fraction of a second can be enough
    # to hit the target when a large job finishes. Keep the same one-second
    # interval for firmware reads and avoid extra wakeups under light load.
    samples = 20 if limit > MID else 5
    for _ in range(samples):
        time.sleep(1 / samples)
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
    recovery, retry_at = CEILING, 0
    curve = FanCurve()
    profile, changed = None, 0
    last, ticks, count = activity()
    energy = read(RAPL / "energy_uj")
    notify.send(b"READY=1")
    while True:
        previous_limit = limit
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
        desired = curve.step(now, peak)
        rpm = [read(fans / f"fan{i}_input") for i in (1, 2, 4, 5, 6, 7)]
        fans_ok = airflow_ok(desired, rpm)
        recovery, retry_at = recovery_step(
            recovery, retry_at, now, previous_limit, peak, new_count != count
        )
        cap = min(recovery, airflow_cap(rpm)) if profile else BASE
        target, cool = power_step(
            limit,
            cool,
            busy,
            watts,
            peak,
            new_count != count or elapsed > 3,
            turbo == TURBO and cap > BASE,
        )
        target = min(target, cap)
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
