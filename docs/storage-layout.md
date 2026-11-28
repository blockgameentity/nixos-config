# Storage layout

## Status and safety

No production disk is selected or modified by this repository. `desu.storage.enable` defaults to
false and only mounts an **already created** LUKS2/Btrfs pool after stable identifiers are supplied.
It never partitions, wipes, formats, converts RAID profiles or enables degraded read-write mounts.
The two desktop NVMe drives and removable USB drive are excluded. The old CachyOS installation
must remain intact until its data is copied and the operator explicitly approves erasure.

The candidate SATA devices are unverified inventory, not a configuration. Confirm models,
firmware, exact bytes, media type, transport, SMART/NVMe health and existing data before use.
The hypothetical 1 TB and PS4 500 GB HDDs remain excluded until physically confirmed healthy.

## Recommended architecture

Use one LUKS2 container per data partition, then one multi-device Btrfs filesystem across the
unlocked containers, with **RAID1 for data and metadata**. The default `single` system profile is
appropriate: small system block groups benefit little from another copy, while data and metadata
retain two copies. The root boot pool stays separate. Use `/srv/storage` for application data and
`/srv/nfs` for a separate, ordinary NFS export; never export OxiCloud's internal `.blobs` tree.

Btrfs RAID1 places two copies of each allocated block group on different physical devices. It does
not make identical whole-disk mirrors. For byte sizes `s`, the optimistic upper bound is:

```text
min(sum(s) / 2, sum(s) - max(s))
```

The example 4 + 1 + 1 + 0.5 + 0.5 + 0.25 TB inventory therefore has a theoretical 3.25 TB
maximum. The confirmed-only 4 + 1 + 0.5 + 0.25 TB example is 1.75 TB. These are not promises:
partition alignment, EFI, LUKS headers, Btrfs block-group allocation, metadata, existing system
usage, compression variability, caches and operational free space reduce usable capacity. Cloud
capacity is a separate, non-redundant primary tier and may already contain unrelated data.

```console
python3 scripts/storage_inventory.py --capacity \
  4000000000000 1000000000000 1000000000000 500000000000 500000000000 250000000000
```

## Alternatives

| Design | Consequence |
| --- | --- |
| Combined Btrfs RAID1 | Maximum useful two-copy capacity with mismatched disks; HDD-limited writes and mixed latency. |
| Split SSD/HDD pools | Predictable fast pool, but the hypothetical example falls from 3.25 TB to about 2.25 TB total. |
| mdadm RAID1 | Requires pairwise equal-sized partitions and loses the flexible mixed-device allocation. |
| RAID0/stripe | More capacity/performance but one member loss can destroy the whole pool; rejected. |
| RAID5/6, including Btrfs RAID5/6 | Unsuitable for this small mixed fleet; Btrfs write-hole limitations are documented upstream. |
| RAID1C3 | Three copies reduce capacity further and are unnecessary for the stated two-copy target. |
| ZFS mirrors | Mature checksums and administration, but pairwise mirror expansion wastes the mixed-size advantage and changes the existing Btrfs architecture. |

Do not use hardware RAID, SATA port multipliers or permanent USB-SATA RAID members. Btrfs does
not provide SSD-first placement or transparent SSD caching in this pool. Databases will not
necessarily reside on SSDs. A separate scratch filesystem can hold disposable compiler/cache data,
but explicitly reduces redundant capacity and must not contain irreplaceable database state.

## Unlocking and boot

The module requests each LUKS passphrase in initrd by default, then runs a stage-1 `btrfs device scan` service before `initrd-fs.target`.
Interactive console unlock is the safest initial headless design. Authenticated initrd SSH can
provide remote unlock, but adds network, host-key and credential exposure and requires deliberate
firewall design. TPM unlock improves unattended restarts but trusts firmware/boot measurements;
without a correctly configured measured boot chain it can offer weak protection against tampering.
No LUKS key or passphrase belongs in Git or the Nix store. A `keyFile` option is restricted to a
root-only `/var/lib/secrets/<name>` path, but interactive unlock is recommended initially.

Keep ESP on vfat. Btrfs RAID1 does not duplicate it. A secondary manually maintained ESP can hold
Limine and recovery kernels, but requires its own tested update/firmware-entry procedure; an NVMe
failure may still require selecting the fallback entry or using rescue media. Do not claim
automatic boot failover without testing the motherboard and bootloader update path.

The generated mount requires every member, scans devices in initrd, and avoids `degraded`. Listed
application units use `requiresMountsFor`, so a missing pool stops them rather than letting them
write into an empty root-directory mountpoint. Weekly TRIM and scheduled Btrfs scrub are used;
`allowDiscards` on LUKS is opt-in because it exposes allocation patterns.

## Final configuration

After physical migration approval, fill only verified identifiers in a non-secret host module:

```nix
desu.storage = {
  enable = true;
  devices = [
    { name = "pool-a"; device = "/dev/disk/by-id/ata-REAL_ID-part2"; }
    { name = "pool-b"; device = "/dev/disk/by-id/nvme-REAL_ID-part3"; }
  ];
  serviceUnits = [ "oxicloud.service" "zipline.service" ];
};
```

The example IDs are intentionally invalid placeholders. Do not enable until the migration runbook
is complete and the exact devices have been checked twice.
