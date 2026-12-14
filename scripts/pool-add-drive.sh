#!/usr/bin/env bash
# Run as root on desu: WIPE one new drive and add it to the HDD pool
# (modules/bulk.nix), the Btrfs filesystem behind /srv/bulk and /srv/zipline.
#
#   sudo scripts/pool-add-drive.sh /dev/disk/by-id/ata-MODEL_SERIAL
#
# The drive gets one GPT partition with LUKS2 (the pool's key file) and joins
# the mounted filesystem live: its space is usable at once by every subvolume,
# nothing moves. Check the drive first (docs/sata-expansion.md, health gates).
#
# Then, straight away: add the printed line to desu.bulk.extraDevices in
# hosts/desu/local.nix and deploy. Until then the new member is not unlocked at
# boot, and a pool with a locked member does not mount.
#
# Redundancy: data stays "single" (all the space, one copy; losing a drive
# loses the files with data on it). Metadata is made RAID1 here, which costs
# little. For RAID1 data too (half the space, survives one dead drive):
#   sudo btrfs balance start -dconvert=raid1,soft /mnt/bulk/hdd
set -euo pipefail

KEY=/var/lib/secrets/bulk-hdd.key
POOL=/mnt/bulk/hdd
DISK="${1:?usage: pool-add-drive.sh /dev/disk/by-id/<drive>}"
PART=$DISK-part1

[[ $(id -u) == 0 ]] || { echo "run with sudo" >&2; exit 1; }
[[ $DISK == /dev/disk/by-id/* ]] || { echo "use the drive's /dev/disk/by-id path" >&2; exit 1; }
dev=$(readlink -f "$DISK")
[[ -b $dev ]] || { echo "$DISK not found" >&2; exit 1; }
mountpoint -q "$POOL" || { echo "the pool is not mounted at $POOL" >&2; exit 1; }
[[ -s $KEY ]] || { echo "$KEY missing" >&2; exit 1; }
if lsblk -nro MOUNTPOINTS "$dev" | grep -q .; then
  echo "something on $dev is mounted; refusing" >&2
  exit 1
fi
# Refuse a drive that is already part of a Btrfs or LUKS setup we know.
for p in "$dev" "$dev"?*; do
  [[ -b $p ]] || continue
  case "$(blkid -o value -s TYPE "$p" 2>/dev/null || true)" in
    crypto_LUKS|btrfs) echo "$p already holds $(blkid -o value -s TYPE "$p"); refusing" >&2; exit 1 ;;
  esac
done

# Next free mapper name after bulk-hdd: bulk-2, bulk-3, ...
n=2
while [[ -e /dev/mapper/bulk-$n ]]; do n=$((n + 1)); done
name=bulk-$n

lsblk -o NAME,SIZE,MODEL,SERIAL "$dev"
read -rp "Wipe $DISK and add it to the pool as $name? Type yes: " answer
[[ $answer == yes ]] || { echo "aborted"; exit 1; }

wipefs -aq "$dev"
printf 'label: gpt\n,,L\n' | sfdisk -q --wipe always "$dev"
udevadm settle
cryptsetup luksFormat --batch-mode --type luks2 --label "$name" --key-file "$KEY" "$PART"
cryptsetup open --key-file "$KEY" "$PART" "$name"
btrfs device add "/dev/mapper/$name" "$POOL"
# Metadata on two drives once there are two: cheap, and a single bad sector in
# metadata can otherwise take the whole filesystem with it.
btrfs balance start -mconvert=raid1,soft "$POOL"
header=/root/$name.luks-header
cryptsetup luksHeaderBackup "$PART" --header-backup-file "$header"

btrfs filesystem usage -T "$POOL"
cat <<EOF

Added. Now, before any reboot:
  1. hosts/desu/local.nix, desu.bulk.extraDevices: add "$PART"
  2. deploy desu
  3. keep $header with the operator's secrets (outside the server), then delete it here
EOF
