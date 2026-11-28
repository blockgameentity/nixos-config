# Physical storage migration

## Stop conditions

No destructive commands are authorized yet. Before partitioning or formatting, produce a table of
every source partition, filesystem, mountpoint and byte count and state exactly which data will be
destroyed. Obtain explicit confirmation that important data is copied elsewhere and readable, or
that the named data may be deleted. Moving the sole copy from a desktop HDD to a server pool is not
a safe migration.

Do not touch desktop `nvme1n1`, desktop `nvme0n1`, or the removable 14.4 GiB USB device. Do not
erase the server NVMe/CachyOS installation until separately approved. `/dev/sda`, `/dev/sdb` and
`/dev/sdc` are inventory notes only; Linux enumeration can change after moving hardware.

## Preparation

1. Run `python3 scripts/storage_inventory.py --output /root/storage-inventory.json` on both machines
   and keep reports private. Review mounts, UUIDs, exact bytes, model/media type and stable IDs.
2. Run `scripts/storage_health.py /dev/disk/by-id/<candidate> --mount /` and review full output.
   Complete approved short/extended SMART tests (`docs/sata-expansion.md`). Do not admit unhealthy
   drives or hypothetical spares.
3. Install the reviewed controller, GPU and drives. Verify PCIe links, native AHCI visibility,
   temperatures and stable identifiers. Keep both desktop NVMe drives installed in the desktop.
4. Copy existing `cold`, `vrchat`, `games` and server data to verified storage not being migrated.
   Record checksums for important files and application-consistent database dumps where relevant.
5. Calculate capacity from **post-partition byte sizes**. Reserve free space for Btrfs metadata,
   uploads, migrations, read cache and recovery; do not fill the pool to its theoretical maximum.

## Approved installation sequence (not executable automation)

Only after explicit device-by-device approval: unmount each source, recheck its stable ID and serial,
create the reviewed GPT/data partitions and independent LUKS2 containers, securely retain recovery
passphrases and LUKS headers, unlock all containers, create Btrfs with `-d raid1 -m raid1`, create
`@data` and `@nfs` subvolumes, and mount read-only initially for inspection. Use RAID1C3 only if a
new capacity/availability decision requires it; never use Btrfs RAID5/6 for this deployment.

`cryptsetup luksHeaderBackup` output is sensitive and belongs on separately retained encrypted
media. Test header restoration only on disposable images. Losing all passphrases/key slots or the
remote encryption key permanently loses that encrypted data.

Copy data onto the new pool while old sources remain intact, compare checksums and application
exports, then enable `desu.storage` with real IDs and service dependencies. Test locked-boot,
normal unlock, scrub and service failure when the mount is absent. Only after an explicit final
acceptance should old sources be repurposed; that deletion is a separate approval.

## Unlock choices

Interactive initrd unlock is implemented. Remote initrd SSH requires a separately reviewed host
key, Tailscale/early-network route and recovery console; TPM-backed unlock requires measured-boot
analysis and recovery keys. Neither is silently enabled. ESP redundancy requires maintaining a
second Limine ESP and firmware boot entry; test it rather than assuming Btrfs replicates `/boot`.

## Storage monitoring

Use the inventory/health scripts plus `journalctl -k`, `btrfs device stats /srv/storage`,
`btrfs scrub status /srv/storage`, `btrfs filesystem usage /srv/storage` and SMART/NVMe logs.
Alert on nonzero corrected/uncorrectable device errors, failed scrub, missing devices, temperature
and shrinking free space. No large monitoring stack is required. Keep cache/upload staging quotas
below free-space reserves, and do not start remote eviction during cloud outages or full local
filesystem conditions.
