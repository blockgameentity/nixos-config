"""Pure policy tests. These never open any hardware controls."""

import unittest
from unittest.mock import patch

import cpu_power
from cpu_power import BASE, CEILING, MID, FanCurve, airflow_ok, power_step


class CoolingTests(unittest.TestCase):
    def test_short_turbo_and_recovery(self):
        step = cpu_power.turbo_step
        self.assertEqual(step(253, 4, 140, 70, False, surge=True), 195)
        self.assertEqual(step(253, 4, 140, 70, False), 253)
        self.assertEqual(step(253, 28, 250, 76, False), 195)
        self.assertEqual(step(253, 28, 200, 81, False), 195)
        self.assertEqual(step(195, 28, 209, 74, False), 195)
        self.assertEqual(step(195, 28, 125, 60, True), 195)
        self.assertEqual(step(195, 28, 125, 60, False), 253)
        self.assertEqual(step(195, 4, 85, 50, False), 253)

    def test_ramp_and_ceiling(self):
        power, cool = BASE, 0
        for _ in range(60):
            target, cool = power_step(power, cool, 27, power, 70, False, True)
            self.assertLessEqual(power, target)
            self.assertLessEqual(target, min(CEILING, power + 15))
            power = target
        self.assertEqual(power, CEILING)

    def test_warm_and_hot(self):
        self.assertEqual(power_step(190, 1, 25, 190, 77, False, True)[0], 190)
        self.assertLess(power_step(190, 1, 25, 190, 80, False, True)[0], 190)
        for temp, throttled in [(83, False), (60, True)]:
            power, cool = power_step(190, 1, 25, 190, temp, throttled, True)
            self.assertEqual(power, BASE)
            for _ in range(10):
                power, cool = power_step(power, cool, 27, BASE, 60, False, True)
                self.assertEqual(power, BASE)

    def test_no_boost_when_load_or_cooling_disappears(self):
        for busy, watts, ok in [(4, 130, True), (20, 50, True), (28, 180, False)]:
            self.assertEqual(power_step(190, 1, busy, watts, 65, False, ok)[0], BASE)

    def test_partial_load(self):
        power, cool = BASE, 0
        for _ in range(30):
            power, cool = power_step(power, cool, 12, power, 65, False, True)
        self.assertEqual(power, MID)
        self.assertEqual(power_step(CEILING, 0, 12, CEILING, 70, False, True)[0], MID)
        self.assertEqual(
            power_step(CEILING, 0, 17, CEILING, 70, False, True)[0], CEILING
        )
        self.assertEqual(power_step(MID, 1, 17, MID, 70, False, True)[0], MID)

    def test_drop_between_firmware_polls(self):
        # A brief 12-thread interval, recovery, then a thermal event.
        samples = [(0, 0, 0)] + [
            (i / 20, 60 + (i - 1) * 140, int(i >= 3)) for i in range(1, 21)
        ]
        with (
            patch.object(cpu_power, "HZ", 100),
            patch.object(cpu_power.time, "sleep") as pause,
            patch.object(cpu_power, "activity", side_effect=samples),
            patch.object(cpu_power, "read", side_effect=[CEILING * 1000000, 160000000]),
            patch.object(cpu_power, "set_limit", side_effect=lambda _, w: w) as write,
        ):
            self.assertEqual(
                cpu_power.guard_load(CEILING, None, 0, 253, 10**9), (BASE, False)
            )
            self.assertEqual(
                [call.args[1] for call in write.call_args_list], [MID, BASE]
            )
            self.assertEqual(pause.call_count, 20)
            pause.assert_called_with(0.05)

    def test_fast_burst_across_energy_wrap(self):
        with (
            patch.object(cpu_power, "HZ", 100),
            patch.object(cpu_power.time, "sleep"),
            patch.object(cpu_power, "activity", side_effect=[(0, 0, 0), (0.2, 560, 0)]),
            patch.object(cpu_power, "read", side_effect=[990000000, 40000000]),
        ):
            self.assertEqual(
                cpu_power.guard_load(BASE, None, 0, 253, 10**9), (BASE, True)
            )

    def test_steady_fans_through_bursts_and_power_resets(self):
        curve = FanCurve()
        # Alternate idle, gaming, near-TCC bursts and sudden cooldowns.
        # The old five-sample window would request maximum airflow, even
        # while power was already falling and individual readings were cool.
        trace = [45] * 30 + [66, 75, 79, 81, 83, 84, 83, 81, 60, 53] * 8
        for now, peak in enumerate(trace):
            self.assertEqual(curve.step(now, peak), "base")
        # A throttle event still cancels extra power immediately.
        self.assertEqual(power_step(190, 1, 25, 190, 65, True, True)[0], BASE)
        self.assertEqual(curve.step(len(trace), 65), "base")

    def test_lightly_threaded_boost_in_vr(self):
        for peak in (65, 75, 82):
            self.assertEqual(cpu_power.turbo_step(253, 4, 140, peak, False), 253)
        self.assertEqual(cpu_power.turbo_step(195, 4, 95, 70, False), 253)

    def test_sustained_heat_and_emergency(self):
        for peak, expected in [
            (77, "base"),
            (78, "balanced"),
            (80, "load"),
            (82, "hot"),
        ]:
            curve = FanCurve()
            for now in range(21):
                actual = curve.step(now, peak)
                if now < 8:
                    self.assertEqual(actual, "base")
            self.assertEqual(actual, expected)
        self.assertEqual(FanCurve().step(0, 87), "hot")

    def test_cooldown_is_gradual_and_requires_cooler_readings(self):
        curve = FanCurve()
        self.assertEqual(curve.step(0, 87), "hot")
        for now in range(1, 20):
            self.assertEqual(curve.step(now, 78), "hot")
        expected = ["hot"] * 9 + ["load"] * 15 + ["balanced"] * 30 + ["base"]
        for now, profile in enumerate(expected, start=20):
            self.assertEqual(curve.step(now, 65), profile)

    def test_short_dip_does_not_restart_the_whole_heat_window(self):
        curve = FanCurve()
        for now in range(8):
            self.assertEqual(curve.step(now, 80), "base")
        self.assertEqual(curve.step(8, 70), "base")
        self.assertEqual(curve.step(10, 79), "base")
        self.assertEqual(curve.step(11, 79), "balanced")
        for now in range(12, 100):
            self.assertEqual(curve.step(now, 75), "balanced")

    def test_late_poll_is_not_a_sustained_temperature(self):
        curve = FanCurve()
        self.assertEqual(curve.step(0, 55), "base")
        self.assertEqual(curve.step(40, 84), "base")
        self.assertEqual(curve.step(41, 87), "hot")
        self.assertEqual(curve.step(100, 55), "hot")

    def test_each_tachometer_matters(self):
        normal = [1400, 2300, 2500, 1300, 1300, 1300]
        self.assertTrue(airflow_ok("base", normal))
        self.assertEqual(cpu_power.airflow_cap(normal), cpu_power.WARMUP)
        self.assertFalse(airflow_ok("load", normal))
        load = [2100, 3100, 3300, 1900, 1900, 1800]
        self.assertTrue(airflow_ok("load", load))
        for index in range(len(load)):
            stalled = load.copy()
            stalled[index] = 0
            self.assertFalse(airflow_ok("load", stalled))
            self.assertEqual(cpu_power.airflow_cap(stalled), BASE)
        self.assertEqual(
            cpu_power.airflow_cap([1100, 2300, 2000, 1000, 1000, 1000]), BASE
        )

    def test_pump_warmup_and_recovery(self):
        for pump, expected in [
            (0, BASE),
            (1600, MID),
            (2300, cpu_power.WARMUP),
            (3100, CEILING),
            (2300, cpu_power.WARMUP),
        ]:
            rpm = [1400, pump, 2500, 1300, 1300, 1300]
            self.assertEqual(cpu_power.airflow_cap(rpm), expected)

    def test_sustained_power_after_thermal_reset(self):
        step = cpu_power.recovery_step
        # A burst at the stock limit does not affect the next parallel job.
        self.assertEqual(step(CEILING, 0, 10, BASE, 84, True), (CEILING, 0))
        for peak, throttled in [(74, True), (83, False)]:
            cap, deadline = step(CEILING, 0, 10, CEILING, peak, throttled)
            self.assertEqual((cap, deadline), (200, 130))
            self.assertEqual(step(cap, deadline, 129, 200, 65, False), (200, 130))
            self.assertEqual(step(cap, deadline, 130, 200, 65, False), (CEILING, 0))

    def test_hot_workload_backs_off_from_actual_limit(self):
        step = cpu_power.recovery_step
        # A pump-limited job can trip at 200 W before reaching 208 W.
        cap, deadline = step(CEILING, 0, 10, 200, 76, True)
        self.assertEqual((cap, deadline), (190, 130))
        for now, expected in [(40, 180), (70, 170), (100, MID)]:
            cap, deadline = step(cap, deadline, now, cap, 83, False)
            self.assertEqual((cap, deadline), (expected, now + 120))
        self.assertEqual(step(cap, deadline, 210, BASE, 60, False), (MID, 220))
        self.assertEqual(step(cap, deadline, 220, MID, 65, False), (CEILING, 0))

    def test_hot_build_does_not_retry_on_a_timer(self):
        step = cpu_power.recovery_step
        cap, retry = step(CEILING, 0, 0, CEILING, 72, True)
        # Repeated short dips below 70 C during a long 200 W job.
        for now in range(1, 361):
            peak = 68 if now % 10 == 1 else 73
            cap, retry = step(cap, retry, now, 200, peak, False)
            self.assertEqual(cap, 200)
        self.assertEqual(step(cap, retry, 374, 200, 70, False)[0], 200)
        self.assertEqual(step(cap, retry, 375, 200, 70, False), (CEILING, 0))
        # A thermal event between cool readings also interrupts recovery.
        cap, retry = step(cap, retry, 374, BASE, 60, True)
        self.assertEqual((cap, retry), (200, 389))
        self.assertEqual(step(cap, retry, 389, BASE, 60, False), (CEILING, 0))
