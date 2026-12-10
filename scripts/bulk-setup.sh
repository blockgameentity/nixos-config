#!/usr/bin/env bash
# One-off, run as root on desu: archive the old Ubuntu install on the 1 TB HDD,
# then WIPE the HDD and make it the encrypted Bulk disk (modules/bulk.nix).
#
# Expects bulk-hdd.key next to this script. Stops before touching the disk if
# the archive cannot be made and checked. Safe to re-run: an existing, checked
# archive is kept, and the wipe only happens while the old Ubuntu LVM is there.
set -euo pipefail

DISK=/dev/disk/by-id/ata-WDC_WD10EZEX-21WN4A0_WCC6Y6SZJYLR
PART=$DISK-part1
KEY=/var/lib/secrets/bulk-hdd.key
ARCHIVE_DIR=/srv/storage/archive
ARCHIVE=$ARCHIVE_DIR/old-ubuntu-root.tar.zst
ZSTD=/etc/profiles/per-user/desu/bin/zstd
OWNER=desu
here=$(dirname "$(readlink -f "$0")")
old=/mnt/old-ubuntu
new=/mnt/bulk-setup

[[ $(id -u) == 0 ]] || { echo "run with sudo" >&2; exit 1; }
[[ -x $ZSTD ]] || { echo "zstd not found at $ZSTD" >&2; exit 1; }
dev=$(readlink -f "$DISK")
[[ -b $dev ]] || { echo "HDD $DISK not found" >&2; exit 1; }
if lsblk -nro MOUNTPOINTS "$dev" | grep -q .; then
  echo "something on $dev is mounted; refusing" >&2
  exit 1
fi

cleanup() {
  mountpoint -q "$old" && umount "$old"
  mountpoint -q "$new" && umount "$new"
  [[ -e /dev/mapper/bulk-hdd ]] && cryptsetup close bulk-hdd
  rmdir "$old" "$new" 2>/dev/null
  true
}
trap cleanup EXIT

# 1. Archive the whole old root filesystem (OS, /home, /srv, Docker volumes),
#    minus its swap file, onto the NVMe.
if [[ ! -s $ARCHIVE ]]; then
  vgchange -ay ubuntu-vg >/dev/null
  mkdir -p "$old"
  mount -o ro /dev/ubuntu-vg/ubuntu-lv "$old"
  install -d -m 0700 "$ARCHIVE_DIR"
  echo "archiving the old Ubuntu install (about 50 GB; this takes a while)..."
  tar --xattrs --acls --numeric-owner --one-file-system --exclude=./swap.img \
    -C "$old" -I "$ZSTD -T0 -6" -cf "$ARCHIVE.part" .
  # Check: the archive decompresses and lists as many entries as the disk has.
  # (tar skips sockets, so they are not counted.)
  want=$(cd "$old" && find . -xdev ! -path ./swap.img ! -type s | wc -l)
  got=$(tar -I "$ZSTD -d" -tf "$ARCHIVE.part" | wc -l)
  if [[ $got != "$want" ]]; then
    echo "archive check failed: $got entries in the archive, $want on disk" >&2
    exit 1
  fi
  mv "$ARCHIVE.part" "$ARCHIVE"
  chmod 0600 "$ARCHIVE"
  umount "$old"
  echo "archived $want entries to $ARCHIVE ($(du -h "$ARCHIVE" | cut -f1))"
else
  echo "archive already there: $ARCHIVE ($(du -h "$ARCHIVE" | cut -f1))"
fi

# 2. Wipe the HDD: only while it still holds the old Ubuntu install, so a
#    re-run never re-formats a disk that is already the Bulk disk.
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
