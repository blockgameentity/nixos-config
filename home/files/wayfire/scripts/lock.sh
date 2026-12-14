#!/usr/bin/env bash
# lock.sh - swaylock with each monitor's current wallpaper, blurred and dimmed.
#
# slideshow.sh, or ame (docs/ame.md) when it draws the background, keeps
# $XDG_RUNTIME_DIR/wayfire-wallpaper/<output> pointing at a ready-made lock
# image for whatever that output shows, so locking costs nothing
# extra and is instant (it also runs before suspend). An output without one, or
# a session without the slideshow, gets swaylock's plain Renai background from
# its config (home/gui-theme.nix). Extra arguments go to swaylock (-f, ...).
#
# Every lock path runs this: the Super+L binding, the ironbar power menu,
# wlogout's Lock (loginctl lock-session, handled by swayidle) and idle.sh.

set -euo pipefail

current="${XDG_RUNTIME_DIR:-/tmp}/wayfire-wallpaper"
images=()
for link in "$current"/*; do
    [[ -e "$link" ]] || continue   # also skips links whose image was pruned
    images+=(--image "$(basename "$link"):$(readlink -f "$link")")
done

exec swaylock --scaling fill "${images[@]}" "$@"
