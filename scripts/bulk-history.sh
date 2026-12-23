# Local recovery for accidental changes between off-site backups.
set -euo pipefail
umask 077
now=$(date +%s)
for disk in hdd cold games; do
  (
    src=/mnt/bulk/$disk
    mountpoint -q "$src"
    btrfs subvolume show "$src" >/dev/null
    # Stay in this directory even if the share owner renames it. Never
    # follow a replacement symlink or prune unregistered subvolumes.
    history=$src/.desu-history
    if [[ ! -e $history ]]; then mkdir -m700 "$history"; fi
    [[ ! -L $history ]]
    cd -P "$history"
    [[ $PWD == "$history" && $(stat -c '%u:%a' .) == 0:700 ]]
    [[ $(stat -f -c %i .) == "$(stat -f -c %i "$src")" ]]
    for kind in hourly daily monthly; do
      case $kind in
        hourly) stamp=$(date -u +%Y%m%dT%H); days=1 ;;
        daily) stamp=$(date -u +%Y%m%d); days=91 ;;
        monthly) stamp=$(date -u +%Y%m); days=366 ;;
      esac
      for state in "$STATE_DIRECTORY/$disk-$kind-"*; do
        [[ -f $state ]] || continue
        read -r created id < "$state"
        if (( now - created <= days * 86400 )); then continue; fi
        name=${state##*/}
        [[ ! -L $name && -d $name ]]
        [[ $(btrfs inspect-internal rootid "$name") == "$id" ]]
        btrfs subvolume delete "./$name"
        rm -- "$state"
      done
      name=$disk-$kind-$stamp
      if [[ ! -e $name ]]; then
        btrfs subvolume snapshot -r "$src" "./$name"
        id=$(btrfs inspect-internal rootid "./$name")
        printf '%s %s\n' "$now" "$id" > "$STATE_DIRECTORY/$name"
      fi
    done
  )
done
