"""Pure policy tests. These never open any hardware controls."""

import unittest
from unittest.mock import patch

import cpu_power
from cpu_power import BASE, CEILING, MID, airflow_ok, airflow_step, power_step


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

    def test_fan_hysteresis(self):
        profile, quiet = "base", 0
        for expected in ["base"] * 11 + ["quiet"]:
            profile, quiet = airflow_step(profile, quiet, 85, 52, 52, False, 4)
            self.assertEqual(profile, expected)
        self.assertEqual(airflow_step("base", 10, 170, 72, 74, False, 4), ("base", 0))
        self.assertEqual(airflow_step("hot", 4, 125, 64, 65, True, 4), ("medium", 0))

    def test_quiet_desktop_and_stable_vr(self):
        self.assertEqual(airflow_step(None, 0, 80, 52, 55, False, 4)[0], "quiet")
        for watts, temp, peak in [(80, 52, 55), (125, 65, 83), (130, 69, 71)]:
            self.assertEqual(
                airflow_step("medium", 0, watts, temp, peak, True, 4)[0], "medium"
            )
        self.assertEqual(airflow_step("quiet", 0, 165, 63, 65, False, 24)[0], "base")

    def test_lightly_threaded_boost_in_vr(self):
        # A main thread with a handful of helpers can use stock turbo even
        # when its brief temperature spikes would previously make fans race.
        for peak in (65, 75, 82):
            self.assertEqual(cpu_power.turbo_step(253, 4, 140, peak, False), 253)
            self.assertEqual(
                airflow_step("medium", 0, 130, 68, peak, True, 4)[0], "medium"
            )
        self.assertEqual(cpu_power.turbo_step(195, 4, 95, 70, False), 253)
        self.assertEqual(airflow_step("medium", 0, 160, 67, 69, True, 15)[0], "medium")
        self.assertEqual(airflow_step("medium", 0, 160, 67, 69, True, 24)[0], "base")

    def test_throttle_events_between_temperature_samples(self):
        for events, expected in [(1, "medium"), (4, "balanced"), (5, "hot")]:
            samples = [cpu_power.fan_temperature(65, i < events) for i in range(5)]
            self.assertEqual(
                airflow_step(
                    "medium", 0, 120, sum(samples) / len(samples), 65, True, 4
                )[0],
                expected,
            )
        self.assertEqual(cpu_power.fan_temperature(88, True), 88)

    def test_hot_overrides_both_modes(self):
        for vr in (True, False):
            for temp, peak, expected in [
                (77, 78, "balanced"),
                (80, 81, "load"),
                (82, 83, "hot"),
                (60, 87, "hot"),
            ]:
                self.assertEqual(
                    airflow_step("quiet", 0, 120, temp, peak, vr, 4)[0], expected
                )

    def test_each_tachometer_matters(self):
        quiet = [900, 1600, 1600, 700, 800, 700]
        medium = [1100, 2300, 2000, 1000, 1000, 1000]
        self.assertTrue(airflow_ok("quiet", quiet))
        self.assertFalse(airflow_ok("medium", quiet))
        self.assertTrue(airflow_ok("medium", medium))
        self.assertEqual(cpu_power.airflow_cap("quiet", "medium", medium), BASE)
        self.assertEqual(cpu_power.airflow_cap("medium", "medium", medium), MID)
        self.assertEqual(cpu_power.airflow_cap("medium", "base", medium), MID)
        idle = [1400, 2300, 2500, 1300, 1300, 1300]
        self.assertTrue(airflow_ok("base", idle))
        self.assertEqual(cpu_power.airflow_cap("base", "base", idle), cpu_power.WARMUP)
        self.assertFalse(airflow_ok("load", idle))
        load = [2100, 3100, 3300, 1900, 1900, 1800]
        self.assertTrue(airflow_ok("load", load))
        for index in range(len(load)):
            stalled = load.copy()
            stalled[index] = 0
            self.assertFalse(airflow_ok("load", stalled))
            self.assertEqual(cpu_power.airflow_cap("load", "load", stalled), BASE)

    def test_pump_warmup_and_recovery(self):
        for pump, expected in [
            (0, BASE),
            (1600, MID),
            (2300, cpu_power.WARMUP),
            (3100, CEILING),
            (2300, cpu_power.WARMUP),
        ]:
            rpm = [1400, pump, 2500, 1300, 1300, 1300]
            self.assertEqual(cpu_power.airflow_cap("base", "base", rpm), expected)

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
