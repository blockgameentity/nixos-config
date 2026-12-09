# Storage plan (server)

Status: **agreed direction, not implemented.** Until the data disks are migrated, hosting
data lives in `/srv/storage` on the root NVMe (`desu.hosting.requireStoragePool = false` in
`hosts/desu/local.nix`). This supersedes the all-disk Btrfs RAID1 design in
`docs/storage-layout.md` where they disagree.

## Layout

| Area | Devices | Holds | Copies |
| --- | --- | --- | --- |
| System | 1 TB NVMe | OS, Docker/Podman, CI, PostgreSQL, rclone cache | 1 (dumps go to the Vault) |
| **Vault** | 4 TB HDD (LUKS2) | Everything that can't be recreated: Forgejo (repositories, LFS, database), Overleaf's MongoDB, the cheesetool reseed identity key, Authentik, OxiCloud's own store (every account, shares), database dumps, a `Critical` folder | **2**: encrypted restic copy to the Google AI Pro account every night |
| **Bulk** | 500 GB SSD, 250 GB SSD, 1 TB HDD (each LUKS2), Google AI Ultra via rclone crypt, merged with mergerfs | Media, archives, migrated bulk data, anything replaceable | 1 |

- Only the Vault has a second copy, so only one account's space (about 13% of the total) goes to
  redundancy. A failed Bulk member loses only the files on that member, not the pool.
- Putting critical state on a different drive does not protect it by itself; the nightly copy to
  the other Google account does. The Vault must stay smaller than the Pro account's free space
  (OxiCloud quotas keep it under about 3.5 TB).
- Bulk fills local members first and overflows to Ultra; a mover can push files nobody has
  opened recently to Ultra later. It appears in OxiCloud as an admin-created `local_fs` mount.
- Encryption: LUKS2 on every local disk, rclone crypt (contents and names) on Ultra, restic's own
  encryption on Pro. Google sees object counts and sizes, nothing else. The rclone crypt
  password/salt, restic password and LUKS keys must also be kept outside Google.

## Rejected, and why

- **Google accounts as Btrfs RAID1 members** (s3backer over `rclone serve s3` over crypt): tested
  locally with a stand-in remote. `rclone serve s3` keeps object metadata only in memory, so after
  it restarts s3backer reads fail with I/O errors, compressed blocks come back undecodable and
  crash recovery refuses to mount.
- **Google Drive as OxiCloud's primary store**: OxiCloud stores content-defined chunks of
  about 256 KiB (`blob_handler.rs`), so 20 TB would be roughly 80 million Drive files. Drive
  creates about two files per second per account.
- **All local disks in Btrfs RAID1**: 1.75 TB usable from 5.75 TB.
