#!/usr/bin/env bash
# One-off, run as root on desu BEFORE deploying the config that sets
# desu.hosting.ziplineRoot = "/srv/zipline": creates the @zipline subvolume on
# the HDD pool (modules/bulk.nix) and copies Zipline's existing uploads there
# from /srv/storage/zipline.
#
# Leaves Zipline stopped; deploying starts it on the new path. The old copy is
# kept: delete /srv/storage/zipline yourself once the new one checks out.
# Safe to re-run: the subvolume is only created once, and the copy only runs
# while the new one is empty.
set -euo pipefail

OLD=/srv/storage/zipline
top=/mnt/pool-top

[[ $(id -u) == 0 ]] || { echo "run with sudo" >&2; exit 1; }
[[ -e /dev/mapper/bulk-hdd ]] || { echo "the HDD pool is not unlocked (bulk-hdd)" >&2; exit 1; }

cleanup() {
  mountpoint -q "$top" && umount "$top"
  rmdir "$top" 2>/dev/null
  true
}
trap cleanup EXIT

mkdir -p "$top"
mount -o subvolid=5 /dev/mapper/bulk-hdd "$top"
if [[ ! -d $top/@zipline ]]; then
  btrfs -q subvolume create "$top/@zipline"
  echo "created subvolume @zipline"
fi

if [[ -d $OLD ]] && [[ -z $(ls -A "$top/@zipline") ]]; then
  echo "stopping Zipline and copying $OLD ($(du -sh "$OLD" | cut -f1))..."
  systemctl stop zipline.service
  cp -a "$OLD/." "$top/@zipline/"
  echo "copied"
fi
chown zipline:zipline "$top/@zipline"
chmod 0700 "$top/@zipline"
echo "done: deploy now; Zipline starts on /srv/zipline"
