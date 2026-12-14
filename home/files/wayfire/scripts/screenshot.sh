#!/usr/bin/env bash
# screenshot.sh - ShareX-style capture with grim + slurp (+ satty to annotate),
# bound in wayfire.ini [command].
#
#   screenshot.sh region   PrtSc         Drag a rectangle, on whichever monitor
#                                        the cursor is on (the overlay covers
#                                        all of them, no screen picker).
#                                        On release it is copied to the clipboard
#                                        AND saved - no editor, no extra step.
#                                        The notification has an "Annotate"
#                                        button that opens the shot in satty.
#   screenshot.sh edit     Ctrl+PrtSc    Same selection, straight into satty
#                                        (Enter = copy + save, Esc = discard).
#   screenshot.sh full     Shift+PrtSc   Every monitor at once, copied + saved.
#   screenshot.sh upload   Super+PrtSc   Same selection, saved and uploaded to
#                                        Zipline; the link is copied instead of
#                                        the image. The region/full
#                                        notifications have an "Upload" button
#                                        that does the same afterwards.
#
# Nothing here draws over the screen before capturing: slurp's overlay is gone
# by the time grim reads the outputs, so it never ends up in the image (the
# grey-veil bug flameshot has on wlroots compositors).
#
# Files land in $XDG_PICTURES_DIR/Screenshots (default ~/Pictures/Screenshots).
#
# Uploads go through zipline-upload (home/files/zipline-upload.sh): a permanent
# link on Zipline at i.desu.re, copied to the clipboard.

set -euo pipefail

dir="${XDG_PICTURES_DIR:-$HOME/Pictures}/Screenshots"
mkdir -p "$dir"
file="$dir/screenshot-$(date +%Y-%m-%d_%H-%M-%S).png"

select_region() {
    # Plain rectangle selection: drag to draw it, on any monitor. -d shows the
    # selection size while dragging. Esc cancels: exit quietly.
    slurp -d || exit 0
}

annotate() {
    satty --filename "$1" \
        --output-filename "$file" \
        --copy-command wl-copy \
        --actions-on-enter save-to-clipboard,save-to-file,exit \
        --early-exit
}

copied_and_saved() {
    wl-copy --type image/png <"$file"
    # --action makes notify-send wait for the click (or the timeout), which is
    # fine: this script is its own process, started by Wayfire.
    action=$(notify-send --app-name=Screenshot --icon="$file" --expire-time=6000 \
        --action=annotate=Annotate --action=upload=Upload \
        "Screenshot copied" "Saved to ${file/#$HOME/\~}") || true
    case "$action" in
    annotate) annotate "$file" ;;
    upload) upload "$file" ;;
    esac
}

upload() {
    zipline-upload "$1" >/dev/null
}

case "${1:-region}" in
region)
    geometry=$(select_region)
    grim -g "$geometry" "$file"
    copied_and_saved
    ;;
edit)
    geometry=$(select_region)
    grim -g "$geometry" -t ppm - | annotate -
    ;;
full)
    grim "$file"
    copied_and_saved
    ;;
upload)
    geometry=$(select_region)
    grim -g "$geometry" "$file"
    upload "$file"
    ;;
*)
    echo "usage: $0 [region|edit|full|upload]" >&2
    exit 2
    ;;
esac
