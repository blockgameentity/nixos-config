#!/usr/bin/env bash
# One-off, run as root on desu: WIPE the 1 TB HDD (an old, unneeded Ubuntu
# install) and make it the encrypted Bulk disk (modules/bulk.nix).
#
# Expects bulk-hdd.key next to this script. Safe to re-run: the wipe only
# happens while the old Ubuntu LVM is there.
set -euo pipefail

DISK=/dev/disk/by-id/ata-WDC_WD10EZEX-21WN4A0_WCC6Y6SZJYLR
PART=$DISK-part1
KEY=/var/lib/secrets/bulk-hdd.key
OWNER=desu
here=$(dirname "$(readlink -f "$0")")
new=/mnt/bulk-setup

[[ $(id -u) == 0 ]] || { echo "run with sudo" >&2; exit 1; }
dev=$(readlink -f "$DISK")
[[ -b $dev ]] || { echo "HDD $DISK not found" >&2; exit 1; }
if lsblk -nro MOUNTPOINTS "$dev" | grep -q .; then
  echo "something on $dev is mounted; refusing" >&2
  exit 1
fi

cleanup() {
  mountpoint -q "$new" && umount "$new"
  [[ -e /dev/mapper/bulk-hdd ]] && cryptsetup close bulk-hdd
  rmdir "$new" 2>/dev/null
  true
}
trap cleanup EXIT

# Wipe the HDD: only while it still holds the old Ubuntu install, so a
# re-run never re-formats a disk that is already the Bulk disk.
if vgs ubuntu-vg >/dev/null 2>&1; then
  [[ -s $here/bulk-hdd.key ]] || { echo "bulk-hdd.key missing next to the script" >&2; exit 1; }
  install -d -m 0700 /var/lib/secrets
  install -m 0400 -o root -g root "$here/bulk-hdd.key" "$KEY"
  echo "wiping $DISK ($dev)..."
  vgchange -an ubuntu-vg >/dev/null
  for p in "$dev"?*; do wipefs -aq "$p"; done
  wipefs -aq "$dev"
  printf 'label: gpt\n,,L\n' | sfdisk -q --wipe always "$dev"
  udevadm settle
  cryptsetup luksFormat --batch-mode --type luks2 --label bulk-hdd --key-file "$KEY" "$PART"
  cryptsetup open --key-file "$KEY" "$PART" bulk-hdd
  mkfs.btrfs -q -L bulk /dev/mapper/bulk-hdd
  mkdir -p "$new"
  mount /dev/mapper/bulk-hdd "$new"
  btrfs -q subvolume create "$new/@bulk"
  chown "$OWNER:users" "$new/@bulk"
  umount "$new"
  cryptsetup close bulk-hdd
  # A copy of the LUKS header, so a damaged header is not the end of the disk.
  cryptsetup luksHeaderBackup "$PART" --header-backup-file "$here/bulk-hdd.luks-header"
  chown "$OWNER" "$here/bulk-hdd.luks-header"
  echo "Bulk HDD ready: LUKS2 + Btrfs subvolume @bulk"
else
  echo "no old Ubuntu LVM on the HDD; not wiping it"
fi

rm -f "$here/bulk-hdd.key" "$0"
