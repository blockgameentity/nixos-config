# Storage plan (server)

Status: **Bulk HDD implemented (`modules/bulk.nix`); Google parts not yet.** The Google
remotes wait on an OAuth client: rclone's shared one hit Google's sign-in rate limit on
2026-12-09, and an own Google Cloud app needs consent-screen details to leave Testing (where
tokens expire after 7 days). This supersedes `docs/storage-layout.md` where they disagree.

## Hardware (2026-12-10)

1 TB NVMe (system), 1 TB SATA HDD (WD10EZEX), Google AI Pro (4 TB) and Google AI Ultra
(20 TB). The 4 TB HDD and the SSDs from earlier plans are not in the server.

## Layout

| Area | Where | Holds | Copies |
| --- | --- | --- | --- |
| System | NVMe | OS, containers, CI, PostgreSQL | 1 (database dumps go to the Vault) |
| **Vault** | NVMe, `/srv/storage` | Everything that can't be recreated: Authentik, OxiCloud's store (every account and share), Zipline, Forgejo, Overleaf's MongoDB, the cheesetool reseed key, database dumps, `/srv/storage/archive` | **2**: encrypted restic copy to Google AI Pro every night (planned) |
| **Bulk** | `/srv/bulk`: mergerfs over the HDD (LUKS2 + Btrfs, `/mnt/bulk/hdd`), later Google AI Ultra (rclone crypt) as a second branch | Media, archives, anything replaceable | 1 |

- Only the Vault has a second copy. A failed HDD loses only what was on the HDD.
- The Vault must stay smaller than the Pro account's free space; OxiCloud quotas keep it there.
- Bulk fills the HDD until 50 GB is left, then new files go to the next branch
  (`category.create=ff`, `minfreespace=50G`).
- OxiCloud uses one storage backend at a time (it can migrate between them, not split), so it
  stays on the Vault. Bulk is plain files: reach it with Tailscale SSH/SFTP
  (`sshfs desu@desu:/srv/bulk`, or an rclone `sftp` remote).
- Encryption: LUKS2 on the HDD (key `/var/lib/secrets/bulk-hdd.key`, header backup in the
  operator's secrets folder), rclone crypt (contents and names) on Ultra, restic's own encryption
  on Pro. Google sees object counts and sizes, nothing else. Keep every key outside Google.
- Google accepts about 750 GB of uploads per account per day.

## Setting up the HDD

`scripts/bulk-setup.sh` (run once as root, with `bulk-hdd.key` beside it) archives the old
Ubuntu install that was on the HDD to `/srv/storage/archive/old-ubuntu-root.tar.zst`, checks
the archive, then wipes the HDD and creates LUKS2 + Btrfs with subvolume `@bulk`. It only wipes
while the old `ubuntu-vg` is present. The module unlocks it after boot with `nofail`, so a dead
HDD never blocks booting.

## Rejected, and why

- **Google accounts as Btrfs RAID1 members** (s3backer over `rclone serve s3` over crypt): tested
  locally with a stand-in remote. `rclone serve s3` keeps object metadata only in memory, so after
  it restarts s3backer reads fail with I/O errors, compressed blocks come back undecodable and
  crash recovery refuses to mount.
- **Google Drive as OxiCloud's store**: OxiCloud stores content-defined chunks of about 256 KiB
  (`blob_handler.rs`), so 20 TB would be roughly 80 million Drive files. Drive creates about two
  files per second per account.
