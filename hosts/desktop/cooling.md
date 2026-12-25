# OMEN 45L cooling

The i7-14700K uses Intel's hardware TCC offset. With a 100°C junction limit,
a 17°C offset starts thermal regulation at 83°C. Short overshoots are possible.
The target applies in Linux after `desktop-cooling.service` starts and is
reapplied on resume. This configuration leaves voltage, ratios and current
limits unchanged.

The short-term turbo limit (PL2) starts at 253 W. On this desktop a cold
28-thread start could stay at the thermal target for about 14 seconds even
at stock PL1. The controller checks for bursts every 200 ms between fan
polls. While PL1 is at its default and at least 10 logical CPUs are busy,
the controller temporarily sets PL2 to 195 W if package power exceeds 215 W.
At 80°C or after throttling, the trigger drops to 190 W. This gives the
firmware-controlled pump time to speed up from 1,600 RPM. PL2 returns to
253 W once the CPU is below 76°C without a new throttle event and either
power falls below 175 W or fewer than 10 logical CPUs are busy.

`desktop-cpu-power.service` reads package energy, CPU activity, temperatures,
thermal throttle events and all six connected tachometers. It raises sustained
package power (PL1) from the HP default of 125 W only when demand is high
and cooling has caught up. It estimates busy logical CPUs from CPU time.
With at least 12 busy CPUs it can step up to 160 W. With at least 18 it can
reach 200 W once the pump reaches 2,000 RPM and 208 W at 2,800 RPM. The
controller checks every 50 ms above 160 W and every 200 ms otherwise between
fan polls. It drops to at most 160 W below 16 busy CPUs and to 125 W below
10. This reduces hot spots when a parallel job becomes more concentrated.

At 80°C the controller cuts power. At 83°C, after a thermal event, on loss of
airflow or when parallel work ends, it releases the extra power. A thermal
reset from above 200 W limits the next ramp to 200 W for at least two
minutes. If the reset happens between 161 and 200 W, the next ramp stops
10 W below that limit, down to a minimum ceiling of 160 W. Retrying also
requires 15 seconds at or below 70°C without a new thermal event. Retrying
on a timer alone repeatedly took a busy build from 200 W to 208 W and back
to 125 W. The firmware pump then fell from 3,100 to 2,300 RPM and spun up
again. Short turbo is independent of this recovery period.
The hardware thermal target remains active independently. The supervisor
also restores both power limits if the controller exits or misses its watchdog.

## Steady fan speed

The controller uses **Base** for normal desktop work, VR and parallel builds.
The radiator stays near 2,500 RPM, the three intakes near 1,300 RPM and the
exhaust near 1,400–1,500 RPM. This trades the lowest idle noise for a steady
pitch. The pump remains firmware-controlled and can change speed independently.

The board-specific driver accepts only the presets below. Percentages are fan
duty commands. Quiet and Medium remain available in the driver for testing.
The automatic policy starts at Base and verifies that airflow before raising
the sustained power limit.

| Preset | Radiator | Each intake | Exhaust | Measured RPM, radiator / intake / exhaust |
| --- | ---: | ---: | ---: | --- |
| Quiet | 24% | 27% | 27% | 1,600 / 700–800 / 900 |
| Medium | 31% | 33% | 33% | 2,000 / 1,000 / 1,100 |
| Base | 38% | 40% | 40% | 2,500 / 1,300 / 1,400–1,500 |
| Balanced | 44% | 46% | 46% | 2,900 / 1,500 / 1,700 |
| Load | 53% | 56% | 55% | 3,300 / 1,800–1,900 / 2,100 |
| Hot | 60% | 65% | 60% | 3,600 / 2,100–2,200 / 2,300 |

CPU use, package power and missed temperature spikes can change the power
limits without changing fan speed. The previous five-sample average treated
each interval containing a throttle event as at least 83°C. That could lead
to a fan surge after the cores had already cooled. A few busy P-cores can
also run hot while overall CPU use is low.

Only sustained *measured* heat raises normal fan speed. An emergency
reading of 87°C or higher still requests Hot immediately. The independent
83°C hardware target and the power cuts above do not wait for fan timers.

| Step up to | At or above | Hot time | Step down one level at or below | Continuous cool time |
| --- | ---: | ---: | ---: | ---: |
| Balanced | 78°C | 8 s | 73°C | 30 s |
| Load | 80°C | 12 s | 75°C | 15 s |
| Hot | 82°C | 16 s | 77°C | 10 s |

Each threshold has an independent timer. Below the threshold the timer
loses two seconds per second. A single delayed sensor read contributes at
most two seconds. Cooling down always takes one step at a time.

The P-core frequency ceiling stays at 5.6 GHz.
The [VR performance settings](../../modules/vr-performance.nix)
still reserve separate P-cores for the game and compositor, enable HWP
dynamic boost and limit background E-cores to 1.1 GHz. This leaves package
power available for VRChat's main thread. The actual clock depends on the
load and temperature.

The third channel is an unpopulated exhaust header on this machine. Check
`omen_case` for RPM. The generic `hp` driver reports zero for both fans and its
maximum-speed command has no effect on this board.

```sh
systemctl status desktop-cpu-power.service
sensors 'omen_case-*' 'coretemp-*'
sudo cat /sys/class/powercap/intel-rapl:0/constraint_0_power_limit_uw
sudo cat /sys/class/powercap/intel-rapl:0/constraint_1_power_limit_uw
cat /sys/devices/system/cpu/cpu0/thermal_throttle/package_throttle_count
nix build --no-link .#checks.x86_64-linux.desktop-cooling-tests
```

To stop adaptive power and leave the base fan preset active, run
`sudo systemctl stop desktop-cpu-power.service`. Start it again with
`sudo systemctl start desktop-cpu-power.service`. Sleep and reboot restart
the policy. The controller does not attempt to stop fans or release them
using undocumented zero-duty commands.

## Measurements on this desktop

During mixed work the old controller took the radiator from 2,000 to
2,900 RPM and back down within one minute. It requested Balanced around
five busy logical CPUs, and the radiator was still at 2,900 RPM when the
controller reported 58°C. Replaying those temperature readings through the
steady controller kept Base throughout.

After the switch, the radiator reached 2,500 RPM in four seconds. All 373
readings over the next six minutes showed 2,500 RPM as CPU activity ranged
from about 13% to full load. The exhaust stayed at 1,400–1,500 RPM and all
three intakes at 1,200–1,300 RPM. The pump varied from 2,300 to 3,200 RPM.
Brief thermal events still triggered the power guard. This was live desktop
and build activity, without a headset session or an acoustic measurement.

### Fixed-power tests

The CPU-only tests used zlib workers pinned to logical CPUs. Other builds
shared the machine. To reduce the effect of scheduling, the comparison sums
each worker's MiB per CPU-second. Changes around 1% are hard to distinguish
from run-to-run variation here. Wall time varied more. These tests did not
measure headset frame times, GPU temperatures under gaming load or sound
pressure.

| Power | Preset | Radiator | Mean package temperature | Summed MiB per CPU-second |
| ---: | --- | ---: | ---: | ---: |
| 125 W | Load | 3,300 RPM | 53.3°C | 3,035 |
| 125 W | Quiet | 1,600 RPM | 55.2°C | 3,021 |
| 160 W | Base | 2,500 RPM | 62.8°C | 3,311 |
| 160 W | Medium | 2,000 RPM | 63.2°C | 3,292 |
| 208 W | Base, two runs | 2,500 RPM | 73.2°C | 3,530 |
| 208 W | Medium | 2,000 RPM | 73.9°C | 3,558 |
| 210 W | Load, three runs | 3,300 RPM | 74.4°C | 3,551 |

These fixed-power runs used all 28 logical CPUs. The table shows the mean
temperature over the settled portion of each run and throughput over the
whole run. These figures describe individual presets tested during tuning.

The final two series compared Base at 208 W with Load at 210 W. Base
averaged 0.6% lower throughput and peaked at 77°C. Medium at 208 W reached
80°C. The pump varied between runs. In earlier comparisons, 200–205 W
cost about 1.6% relative to 210 W. A single 207 W run was close, so 208 W
is the lowest setting with repeat results within about 1% of the previous
performance.

With one worker pinned to CPU 4 and unrelated builds keeping both core
groups over 98% busy, CPU 4 averaged 3.92 GHz at 115 W and 4.06 GHz at
125 W on Medium. In a separate light interval it averaged 5.48 GHz for
one second with roughly two logical CPUs busy. These readings describe
non-VR work. Keep the 125 W default to preserve headroom for the active
P-cores.

One earlier fixed-power test briefly reached 88°C as workers exited. Later
runs dropped the power limits before stopping the workers. With the initial
quieter policy, the CPU reported a thermal event at 208 W while the pump
was at 2,300 RPM. Ending a 28-worker test also produced a short 84°C spike.
These results prompted the pump thresholds and faster checks above 160 W.
The hardware target is still needed for fast changes in load.

With the pump thresholds active, one thermal event during a busy build
caused a 15-second drop to 125 W. This prompted the two-minute recovery
ceiling. In a separate 103-second stretch at 208 W the radiator stayed at
2,500 RPM, package temperature averaged 72.1°C and peaked at 79°C, and the
throttle counter stayed unchanged.

## Earlier power and temperature tests

Two 48-second runs per limit, in 125/210/210/125 W order with the load fan
preset, used one zlib worker on each logical CPU. Other builds shared the
machine. Summing each worker's MiB per CPU-second gave a 16% increase on
average. Wall time varied with the other jobs.

| PL1 | P-core mean | E-core mean | Highest sample | Thermal events |
| ---: | ---: | ---: | ---: | ---: |
| 125 W | 4.12 GHz | 3.43 GHz | 58°C | 0 |
| 210 W | 4.80 GHz | 3.98 GHz | 79°C | 0 |

An earlier 220 W stress run triggered thermal regulation. A few cores at
high boost can still hit the thermal target even at
125 W PL1. With the earlier 85°C target, a Nix build briefly reached 88°C
and a Rust build reached 89°C. This motivated the extra 2°C of headroom.

With the 83°C target, a 42-second compression run starting at 1,600 pump RPM
peaked at 80°C. The controller used 195 W during the initial surge, restored
PL2 and stepped PL1 up to 210 W. In a separate run, switching from 28 to 12
workers brought PL1 back to 160 W without a new throttle event during the
transition. Mixed desktop work still briefly reached 89°C and triggered
thermal regulation. The target cannot guarantee a maximum temperature.

## Firmware and maintenance

The driver matches HP 8A96, firmware F.34, a software-controllable design
and the verified fan layout. Revalidate after BIOS or hardware changes.
On a mismatch the extra power must stay off. Check the TCC service separately.
A rebuild installs the new kernel module on disk. A reboot loads a changed
driver if the prior version is already resident.

The desktop GM2C/GM2D telemetry follows the
[OMEN desktop fan telemetry project](https://github.com/Xedecimal/omen-led-lcd/tree/42b65e3182ec9d22a938cefcafaa7226b90a26af/omen_fan_hwmon).
The GM32 duty format was cross-checked against the local ACPI tables and
[HP OMEN Gaming Hub](https://apps.microsoft.com/detail/9nqdw009t0t5)
1101.2612.3.0. The untouched pump and unused channel receive the vendor's
skip value. Always verify RPM after a change. Firmware success alone does
not establish that a fan changed speed.
