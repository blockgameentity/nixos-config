# Storage recovery

These procedures reduce avoidable damage; none guarantees recovery without independent copies.
Stop writes before diagnosis when corruption or multiple device errors appear. Never clear Btrfs
device stats, run `btrfs check --repair`, replace a disk or restore a LUKS header reflexively.

## Degraded or missing member

1. Record `lsblk`, `/dev/disk/by-id`, kernel logs, `btrfs filesystem show`, `btrfs device stats`,
   SMART/NVMe health and cabling/controller errors. Distinguish a disconnected device from data
   corruption and a controller/PSU fault.
2. Stop dependent application units. Do not add a blanket degraded mount to boot configuration.
   With RAID1, one missing member may be recoverable by a one-time, operator-reviewed mount using
   `ro,degraded`; repeated degraded mounts can exhaust the permitted degraded transition and must
   not become normal operation.
3. Read only the files needed for recovery. Replace a physically failed member with an approved
   healthy existing device (the no-purchase constraint may require reducing pool membership).
4. Follow the installed kernel/Btrfs documentation for `btrfs replace` from a trusted running
   system, or add the unlocked replacement and `btrfs balance` to restore two-copy profiles. Verify
   member identity, free capacity, profile and device errors before deleting an old device.
5. Run a full scrub and verify data/application consistency. Confirm mounts no longer use degraded
   mode and every expected member is present.

If both copies of a block group are lost or corrupt, RAID1 cannot reconstruct them. A mixed HDD/SSD
pool rebuild is bounded by the slowest member and can take a long time; keep temperatures controlled.

## Filesystem corruption

Capture read-only evidence first. Plain `btrfs check` is diagnostic; `--repair` is explicitly risky
and not a routine fix. A scrub may repair a bad copy from a healthy RAID1 copy when enough intact
redundancy remains, but cannot fix identical logical corruption on both copies. Restore from a
known-good application dump or source copy where available. Test recovery procedures on disposable
loop devices or NixOS VMs, never by failing production members.

## Database recovery

Stop the application and database writers. PostgreSQL recovery needs a consistent data-directory
state or a logical dump; copying a live directory is not sufficient. Preserve the existing directory
and logs before attempted crash recovery. Use the matching PostgreSQL major version, inspect logs,
and restore a logical dump into a fresh cluster when required. Validate references and application
queries before reopening uploads. Zipline file rows and upload bytes must be recovered together;
a missing remote/local object is an availability/data-loss error, never silently treated as a deleted file.

## LUKS or remote-encryption key loss

Retain passphrases, any key files and `luksHeaderBackup` material separately on encrypted media.
A LUKS header backup restores metadata, not a forgotten passphrase; a passphrase does not reconstruct
all destroyed key slots/header copies. Loss of all usable LUKS keys or the sole remote AES-GCM key
makes the corresponding encrypted data permanently unreadable. Key rotation must retain old keys
until verification and rotation jobs complete.

Google account suspension, revoked OAuth tokens, provider deletion and exhausted quota can make
remote-only primary data unavailable or lost. Keep local files serving during outages; return a
temporary-unavailable error for remote-only files. Do not mark them deleted or accept plaintext
fallback uploads.

## Independent-copy limitation

RAID1 handles some single-device failures only. It does not protect against deletion, ransomware,
controller corruption, catastrophic server loss, simultaneous disk failures or encryption-key loss.
Encrypted Google Drive overflow is primary storage. The nightly encrypted Restic repository
lives at `/srv/restic/desu` on the pool's `@restic` subvolume, outside cloud tiering and NFS.
Keep a separate off-site backup. On recovery, unlock the pool and confirm that
`findmnt /srv/restic` shows `@restic` before using `restic-desu snapshots` and
`restic-desu check --read-data`. Automatic repository initialization is disabled.
Restore the complete repository and its original password before restarting the timers.

## Bulk file recovery

On desu, look under `/mnt/bulk/{cold,games,hdd}/.desu-history` as root. The
read-only snapshots use UTC names. Copy the file to a staging directory and
compare it before replacing anything. Hourly snapshots last one day, daily
snapshots 91 days and monthly snapshots 366 days. They share space and failure
risk with the original disk. Check free space after large changes.

`bulk-vault.service` copies the server and worker Restic snapshots, then backs
up the three local branches to a separate encrypted repository on the 5 TB
account. It runs after boot and daily at 05:45, retries failures hourly and
checks 1% of pack data per completed run. Look for each branch's latest
snapshot before relying on coverage. A running initial upload can take days.
The old cold-disk repository, local history and unchanged known damaged
files are excluded. The bootstrap snapshot preserves metadata and salvage.
Files stored only on cloud mounts are outside this job. Automatic moves are off.

From a trusted root shell with Restic and rclone on PATH, use a private empty
directory on a disk with enough free space for the selected files.

```bash
export RCLONE_CONFIG=/var/lib/secrets/rclone.conf
export RESTIC_PASSWORD_FILE=/var/lib/secrets/restic-password
export RESTIC_REPOSITORY=rclone:gdrive4-drive:desu-vault
restic snapshots
restic ls "$snapshot_id"
restic restore "$snapshot_id" --include "$absolute_file_path" --target "$staging_dir" --verify
```

Keep the password and Drive recovery credentials separately on encrypted
offline media. The service checks the repository ID in
`/var/lib/secrets/bulk-vault.id`. Never initialize a replacement over an
unavailable repository. No automatic cloud pruning is enabled. Check remaining
quota with `rclone about gdrive4-drive:` and plan retention before it fills.
