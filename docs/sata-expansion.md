# SATA expansion and hardware validation

## Controller choice

ASM1166 is the preferred first candidate: six native AHCI SATA ports over PCIe 3.0 x2, no port
multiplier and generally lower complexity than an HBA. JMB585 is a smaller native-AHCI alternative.
LSI 9207-8i/9300-8i in IT mode are mature server options, but consume more power, need suitable
cabling/airflow and are excessive for one additional port. Compatibility depends on the actual
motherboard, slot, lanes, firmware, controller board quality and PSU—not chipset reputation alone.

The i5-10600KF lacks integrated graphics. Record which slots the GPU and NVMe adapters occupy and
consult the motherboard manual for CPU/chipset lanes, x16 bifurcation, slot sharing and SATA ports
disabled by M.2 population. Do not infer an electrically sufficient x2 link from slot length.

## Read-only discovery

```console
sudo dmidecode -t baseboard
sudo dmidecode -t slot
lspci -nn
lspci -tv
sudo lspci -vv
lsblk -e7 -b -o NAME,PATH,SIZE,MODEL,SERIAL,TRAN,ROTA,FSTYPE,UUID,MOUNTPOINTS
findmnt
sudo blkid
sudo smartctl --scan
sudo nvme list
sudo btrfs filesystem show
sudo btrfs filesystem usage /
ls -l /dev/disk/by-id/
```

Save serial-bearing output privately. `scripts/storage_inventory.py` redacts parsed `serial` keys
by default, but command stdout can still contain hardware identifiers; review before sharing.

After installation verify the controller appears as AHCI, each disk is directly visible, SMART
works, SSD TRIM is reliable and link speed/width match the slot:

```console
lspci -nn -d ::0106
sudo lspci -s <controller-bus-address> -vv
sudo smartctl -a /dev/disk/by-id/<member>
```

Prefer onboard SATA for the two SSDs, expansion SATA for HDDs, subject to actual lane/port limits.
Check native SMART and error reporting under sustained load. Do not use cheap multipliers,
permanent USB bridges or proprietary RAID mode.

## Health gates

Run read-only SMART/NVMe reports first. Review overall assessment plus power-on hours, reallocated,
pending and uncorrectable sectors, CRC/interface errors, media wear, percentage used, spare
capacity, error log and temperatures. A `PASSED` summary alone is not acceptance.

With explicit operator approval and stable IDs, run non-destructive short tests, then extended
tests for every candidate, especially the PS4 and unknown-age drives:

```console
sudo smartctl -t short /dev/disk/by-id/<member>
sudo smartctl -a /dev/disk/by-id/<member>       # after the reported interval
sudo smartctl -t long /dev/disk/by-id/<member>
sudo smartctl -a /dev/disk/by-id/<member>       # after the reported interval
```

Self-tests consume time and add drive workload; do not run them during migration or scrub. Check
manufacturer specifications for CMR versus SMR. SMR HDDs can suffer severe sustained-write and
rebuild latency and should not be admitted merely to reach nominal capacity. Reject failing,
overheating or repeatedly disconnecting disks.

## Power and cooling

Inventory 12 V/5 V rail capacity, startup current, SATA/Molex connectors and GPU/controller load.
Use only cables made for the exact modular PSU model; never mix modular PSU cables. Provide secure
mounting, strain relief, unobstructed intake/exhaust and airflow across closely spaced HDDs. Monitor
temperatures under scrub and rebuild-like load. An undersized PSU or hot enclosure invalidates an
otherwise sound RAID design.
