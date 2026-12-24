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
        self.assertEqual(power_step(210, 0, 12, 210, 70, False, True)[0], MID)
        self.assertEqual(power_step(210, 0, 17, 210, 70, False, True)[0], 210)
        self.assertEqual(power_step(MID, 1, 17, MID, 70, False, True)[0], MID)

    def test_drop_between_firmware_polls(self):
        # A brief 12-thread interval, recovery, then a thermal event.
        samples = [
            (0, 0, 0),
            (0.2, 240, 0),
            (0.4, 800, 0),
            (0.6, 1360, 1),
            (0.8, 1920, 1),
            (1, 2480, 1),
        ]
        with (
            patch.object(cpu_power, "HZ", 100),
            patch.object(cpu_power.time, "sleep"),
            patch.object(cpu_power, "activity", side_effect=samples),
            patch.object(cpu_power, "read", side_effect=[210000000, 160000000]),
            patch.object(cpu_power, "set_limit", side_effect=lambda _, w: w) as write,
        ):
            self.assertEqual(
                cpu_power.guard_load(210, None, 0, 253, 10**9), (BASE, False)
            )
            self.assertEqual(
                [call.args[1] for call in write.call_args_list], [MID, BASE]
            )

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
        self.assertEqual(airflow_step("load", 5, 2, 120, 60, True), ("hot", 0))
        self.assertEqual(airflow_step("base", 0, 20, 110, 53)[0], "load")
        self.assertEqual(airflow_step("base", 0, 1, 60, 83)[0], "hot")
        profile, quiet = "hot", 0
        for expected in ["hot"] * 9 + ["load"] * 25 + ["base"]:
            profile, quiet = airflow_step(profile, quiet, 2, 60, 52)
            self.assertEqual(profile, expected)

    def test_each_tachometer_matters(self):
        idle = [1400, 2300, 2500, 1300, 1300, 1300]
        self.assertTrue(airflow_ok("base", idle))
        self.assertFalse(airflow_ok("load", idle))
        load = [2100, 3100, 3300, 1900, 1900, 1800]
        self.assertTrue(airflow_ok("load", load))
        for index in range(len(load)):
            stalled = load.copy()
            stalled[index] = 0
            self.assertFalse(airflow_ok("load", stalled))
