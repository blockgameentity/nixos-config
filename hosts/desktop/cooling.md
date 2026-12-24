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
reach 210 W. Between fan polls it checks every 200 ms while boosted, dropping
to at most 160 W below 16 busy CPUs and to 125 W below 10. This reduces hot
spots when a parallel job becomes more concentrated.

At 80°C the controller cuts power. At 83°C, after a thermal event, on loss of
airflow or when parallel work ends, it releases the extra power. The hardware
thermal target remains active independently. The supervisor also restores
both power limits if the controller exits or misses its watchdog.

## Fan settings

The board-specific driver accepts only the presets below. Percentages are fan
duty commands. RPM varies by channel. The pump remains firmware-controlled.

| Preset | Radiator | Three intakes | Rear exhaust |
| --- | ---: | ---: | ---: |
| Base | 38% | 40% | 40% |
| Load | 53% | 56% | 55% |
| Hot, from 82°C or a thermal event | 60% | 65% | 60% |

Fans ramp up before PL1 increases. Cooldown delays limit rapid speed changes.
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

Two 48-second runs per limit, in 125/210/210/125 W order with the load fan
preset, used one zlib worker on each logical CPU. Other builds shared the
machine. Summing each worker's MiB per CPU-second gave a 16% increase on
average. Wall time varied with the other jobs.

| PL1 | P-core mean | E-core mean | Highest sample | Thermal events |
| ---: | ---: | ---: | ---: | ---: |
| 125 W | 4.12 GHz | 3.43 GHz | 58°C | 0 |
| 210 W | 4.80 GHz | 3.98 GHz | 79°C | 0 |

An earlier 220 W stress run triggered thermal regulation, so the policy stops
at 210 W. A few cores at high boost can still hit the thermal target even at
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
