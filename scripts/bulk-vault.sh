# Run by bulk-vault.service. The destination is a separate Restic repository
# on the permanent account, never the writable mergerfs/rclone mount.
set -euo pipefail
umask 077
export RESTIC_REPOSITORY=rclone:gdrive4-drive:desu-vault
export RESTIC_PASSWORD_FILE=/var/lib/secrets/restic-password
# Refresh tokens in a private runtime copy. Leave the live mount config alone.
export RCLONE_CONFIG="$RUNTIME_DIRECTORY/rclone.conf"
install -m600 "$CREDENTIALS_DIRECTORY/rclone.conf" "$RCLONE_CONFIG"
export RCLONE_TPSLIMIT=4 RCLONE_TPSLIMIT_BURST=8 RCLONE_DRIVE_STOP_ON_UPLOAD_LIMIT=true
export RESTIC_CACHE_DIR="$CACHE_DIRECTORY"
# Cap the initial multi-day upload below the per-account daily allowance.
vault() {
  restic --limit-upload 7400 --pack-size 64 --retry-lock 10m "$@"
}
expected=$(cat /var/lib/secrets/bulk-vault.id)
actual=$(vault cat config | jq -er .id)
[[ $expected =~ ^[0-9a-f]{64}$ && $actual == "$expected" ]]
# A killed run (reboot, power cut) leaves a lock that blocks the check below.
# This removes only locks whose process is gone or that stopped refreshing.
vault unlock
for disk in cold games hdd; do
  mountpoint -q "/mnt/bulk/$disk"
  test "$(findmnt -no FSTYPE "/mnt/bulk/$disk")" = btrfs
done
# Avoid repeatedly reading bad sectors. Retry changed or replaced files.
# Keep private filenames and the incident-specific list off the Nix store.
exclude="$RUNTIME_DIRECTORY/excludes"
: > "$exclude"
if [[ -f /var/lib/secrets/bulk-vault-unreadable ]]; then
  while IFS=$'\t' read -r identity name; do
    [[ -n "$name" && "$name" != /* && "$name" != *..* ]]
    file="/mnt/bulk/games/$name"
    if [[ -f "$file" && ! -L "$file" && $(stat -c '%i:%s:%y:%z' "$file") == "$identity" ]]; then
      printf '%s\n' "$file" >> "$exclude"
    fi
  done < /var/lib/secrets/bulk-vault-unreadable
fi
echo "Known unreadable files excluded: $(wc -l < "$exclude")"
backup() {
  local tag=$1
  shift
  echo "Starting $tag"
  vault backup --tag "$tag" --group-by host,tags --one-file-system \
    --exclude='/mnt/bulk/*/.desu-history' --exclude-file="$exclude" \
    --read-concurrency 2 "$@"
}
# Independent checkpoints for the large first upload. Back up the existing
# service snapshots directly instead of archiving a live repository's locks.
vault copy --from-repo /srv/restic/desu --from-password-file "$RESTIC_PASSWORD_FILE"
backup bulk-cold /mnt/bulk/cold --exclude=/mnt/bulk/cold/backups/desu
backup bulk-games /mnt/bulk/games
backup bulk-hdd /mnt/bulk/hdd
vault check --read-data-subset=1%
# No sync, forget or prune. Deletion on the source cannot remove older versions.
