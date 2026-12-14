#!/usr/bin/env bash
# slideshow.sh - wallpaper slideshow on every output, from the server, in Renai.
#
# Images come from $WALLPAPER_DIR: by default wallpapers/ in desu's NFS share
# (/mnt/desu, modules/nfs-clients.nix), so an image dropped in there from any
# machine that mounts the share joins the rotation. Any format lutgen reads
# (png, jpg, webp, ...); order is a version sort of the file names, so 1.png,
# 2.png, 10.png run in that order.
#
# Resolution-exact: a monitor only ever shows images of exactly its size, as it
# displays it (a portrait 1920x1080 panel takes 1080x1920 images; scale does
# not matter, the panel's pixels do), drawn 1:1 with no scaling or cropping. A
# monitor with no image of its size is left alone.
#
# Each image is recolored to the Renai palette (palette.nix, filled in by
# home/wayfire.nix) with lutgen once, and kept in ~/.cache/renai-wallpapers/.
# The server only matters when a new image appears: when the share is
# unreachable (laptop away from home, server down) the slideshow cycles through
# what is cached. Changing the palette or the lutgen options starts a new cache
# and deletes the old one.
#
# awww-daemon (wayfire.ini [autostart]) draws the images and fades between them.
# It remembers the last image per output, so a session starts on that instead of
# black. Monitors of the same size show different images: the nth of them gets
# entry (i + n) of the list of that size, and i advances every $INTERVAL seconds
# and survives restarts.
#
# Lock screen: for every image it shows, the slideshow also keeps a blurred,
# darkened copy (lock/ in the cache) and points
# $XDG_RUNTIME_DIR/wayfire-wallpaper/<output> at it, so lock.sh can hand swaylock
# each monitor's current wallpaper without any work at lock time.
#
# Requires: awww, lutgen, magick (ImageMagick), wlr-randr, jq

set -euo pipefail

# --- config -----------------------------------------------------------------
WALLPAPER_DIR="${WALLPAPER_DIR:-/mnt/desu/wallpapers}"
INTERVAL="${SLIDESHOW_INTERVAL:-1800}"   # seconds between changes (default 30m)
# The palette lutgen maps onto: three neutrals (bg, border, fg) and the colors,
# accents plus five syntax tokens. Only three greys, on purpose: with all of
# palette.nix's greys every blend lands on grey and pictures come out nearly
# monochrome (compared side by side on 2026-12-13). The first entry is also the
# lock screen's dimming color. Quoted: an unquoted word starting with a hash
# sign would be a comment.
COLORS=('#@bg@' '#@border@' '#@fg@' '#@accent@' '#@info@' '#@ok@' '#@warn@'
    '#@error@' '#@tokens.keyword@' '#@tokens.attribute@' '#@tokens.constant@'
    '#@tokens.function@' '#@tokens.string@')
# Gaussian RBF over the 4 nearest palette colors (blending more turns muddy),
# --preserve keeps the picture's own light and dark, and --lum 0.5 weights the
# match toward color rather than grey.
LUTGEN_ARGS=(--gaussian-rbf --nearest=4 --preserve --lum=0.5)
TRANSITION=(--transition-type fade --transition-duration 3 --transition-fps 120)
# ----------------------------------------------------------------------------

CACHE_ROOT="${XDG_CACHE_HOME:-$HOME/.cache}/renai-wallpapers"
STATE_FILE="${XDG_STATE_HOME:-$HOME/.local/state}/wayfire-slideshow.index"
SELF_PIDFILE="${XDG_RUNTIME_DIR:-/tmp}/wayfire-slideshow.pid"
CURRENT_DIR="${XDG_RUNTIME_DIR:-/tmp}/wayfire-wallpaper"   # <output> -> its lock image

log() { printf '[slideshow] %s\n' "$*" >&2; }

for dep in awww lutgen magick wlr-randr jq; do
    if ! command -v "$dep" >/dev/null 2>&1; then
        log "missing dependency: $dep"
        exit 1
    fi
done

# --- single instance: supersede any previous slideshow -----------------------
if [[ -f "$SELF_PIDFILE" ]]; then
    prev="$(cat "$SELF_PIDFILE" 2>/dev/null || true)"
    if [[ -n "${prev:-}" && "$prev" != "$$" ]] && kill -0 "$prev" 2>/dev/null; then
        log "superseding running slideshow (pid $prev)"
        kill "$prev" 2>/dev/null || true
    fi
fi
echo "$$" > "$SELF_PIDFILE"

cleanup() {
    trap - EXIT INT TERM
    if [[ -f "$SELF_PIDFILE" && "$(cat "$SELF_PIDFILE" 2>/dev/null || true)" == "$$" ]]; then
        rm -f "$SELF_PIDFILE"
    fi
}
on_signal() { cleanup; exit 0; }
trap on_signal INT TERM
trap cleanup EXIT

# Interruptible sleep: a SIGTERM trap fires at once instead of after `sleep`.
nap() {
    sleep "$1" &
    wait "$!" 2>/dev/null || true
}

# One cache directory per palette + lutgen settings, so a palette change in
# palette.nix recolors everything again instead of showing stale colors.
key="$(printf '%s\n' "${COLORS[*]}" "${LUTGEN_ARGS[*]}" | sha256sum | cut -c1-12)"
CACHE_DIR="$CACHE_ROOT/$key"
mkdir -p "$CACHE_DIR" "$(dirname "$STATE_FILE")"
find "$CACHE_ROOT" -mindepth 1 -maxdepth 1 -type d ! -name "$key" -exec rm -rf {} +

# Width and height of a PNG, from its IHDR chunk: two big-endian 32-bit
# integers at byte 16. lutgen always writes PNG and keeps the dimensions.
png_size() {
    local -a b
    read -ra b < <(od -An -tu1 -j16 -N8 "$1")
    echo "$(( b[0] << 24 | b[1] << 16 | b[2] << 8 | b[3] ))x$(( b[4] << 24 | b[5] << 16 | b[6] << 8 | b[7] ))"
}

# Recolored copy of one source image (name, size and mtime identify it, so a
# replaced file is recolored again), named <name>.<id>.<W>x<H>.png so its
# resolution is known without opening it. Prints its path, or nothing if
# lutgen cannot read the file.
recolor() {
    local name="$1" size="$2" mtime="$3" id tmp out
    local -a found
    id="$(printf '%s\t%s\t%s' "$name" "$size" "$mtime" | sha256sum | cut -c1-12)"
    # Not an image (or broken): remembered, so it is not retried every round.
    [[ -f "$CACHE_DIR/.unreadable.$id" ]] && return 0
    found=("$CACHE_DIR/${name%.*}.$id".*x*.png)
    if [[ -f "${found[0]}" ]]; then
        printf '%s\n' "${found[0]}"
        return 0
    fi
    tmp="$CACHE_DIR/.tmp.$$.png"
    log "recoloring $name"
    if ! lutgen apply "${LUTGEN_ARGS[@]}" -o "$tmp" "$WALLPAPER_DIR/$name" -- "${COLORS[@]}" >/dev/null 2>&1; then
        rm -f "$tmp"
        touch "$CACHE_DIR/.unreadable.$id"
        log "skipping $name: lutgen could not read it"
        return 0
    fi
    out="$CACHE_DIR/${name%.*}.$id.$(png_size "$tmp").png"
    mv "$tmp" "$out"
    printf '%s\n' "$out"
}

# The images to show, in order. With the share reachable: every source image,
# recolored as needed, and cache entries whose source is gone are dropped.
# Without it: whatever is cached. `timeout` because the share is a soft NFS
# automount and a dead server should cost seconds, not hang the slideshow.
playlist() {
    local listing name size mtime
    if timeout 20 test -d "$WALLPAPER_DIR" \
        && listing="$(timeout 20 find "$WALLPAPER_DIR" -maxdepth 1 -type f ! -name '.*' -printf '%f\t%s\t%T@\n')"; then
        local -a keep=()
        while IFS=$'\t' read -r name size mtime; do
            [[ -n "$name" ]] || continue
            keep+=("$(recolor "$name" "$size" "$mtime")")
        done < <(sort -t$'\t' -k1,1V <<<"$listing")
        local f wanted
        for f in "$CACHE_DIR"/*.png; do
            [[ -e "$f" ]] || continue
            wanted=0
            for k in "${keep[@]}"; do [[ "$k" == "$f" ]] && wanted=1 && break; done
            [[ $wanted == 1 ]] || rm -f "$f" "$CACHE_DIR/lock/$(basename "$f")"
        done
        for k in "${keep[@]}"; do [[ -n "$k" ]] && printf '%s\n' "$k"; done
    else
        find "$CACHE_DIR" -maxdepth 1 -type f -name '*.png' ! -name '.*' | sort -V
    fi
}

# "<name>\t<W>x<H>" per enabled output, W x H as displayed: the current mode,
# swapped when the output is rotated a quarter turn.
# The lock-screen copy of an image: scaled down to 5 % and back up (a cheap,
# smooth blur that keeps nothing legible), then 55 % of the way to the palette's
# background. Made once per image, then linked as the output's current one.
lock_image() {
    local output="$1" img="$2" res="$3" lock
    lock="$CACHE_DIR/lock/$(basename "$img")"
    if [[ ! -f "$lock" ]]; then
        mkdir -p "$CACHE_DIR/lock"
        if ! magick "$img" -resize 5% -blur 0x1 -resize "$res!" \
            -fill "${COLORS[0]}" -colorize 55% "$lock.tmp.png"; then
            rm -f "$lock.tmp.png"
            log "could not make the lock image for $output"
            return 0
        fi
        mv "$lock.tmp.png" "$lock"
    fi
    mkdir -p "$CURRENT_DIR"
    ln -sfn "$lock" "$CURRENT_DIR/$output"
}

outputs() {
    wlr-randr --json | jq -r '.[] | select(.enabled == true)
        | .name as $name
        | (.modes[] | select(.current == true)) as $m
        | if (.transform | test("90|270")) then "\($m.height)x\($m.width)" else "\($m.width)x\($m.height)" end
        | "\($name)\t\(.)"'
}

# awww-daemon starts alongside this script; wait for its socket.
for _ in $(seq 60); do
    awww query >/dev/null 2>&1 && break
    nap 1
done

idx="$(cat "$STATE_FILE" 2>/dev/null || echo 0)"
[[ "$idx" =~ ^[0-9]+$ ]] || idx=0

# --- main loop --------------------------------------------------------------
while true; do
    mapfile -t images < <(playlist)
    count=${#images[@]}
    if (( count == 0 )); then
        log "no wallpapers in $WALLPAPER_DIR and none cached, retrying in 60s"
        nap 60
        continue
    fi

    declare -A taken=()
    while IFS=$'\t' read -r output res; do
        [[ -n "$output" ]] || continue
        fits=()
        for img in "${images[@]}"; do
            [[ "$img" == *".$res.png" ]] && fits+=("$img")
        done
        if (( ${#fits[@]} == 0 )); then
            log "$output: no $res wallpaper, leaving it as it is"
            continue
        fi
        # The nth output of this size, so same-size monitors differ.
        n=${taken[$res]:-0}
        taken[$res]=$(( n + 1 ))
        img="${fits[$(( (idx + n) % ${#fits[@]} ))]}"
        # --resize no: the image is exactly the output's size, drawn 1:1.
        if awww img -o "$output" --resize no "${TRANSITION[@]}" "$img" 2>/dev/null; then
            log "$output ($res) -> $(basename "$img")"
            lock_image "$output" "$img" "$res"
        else
            log "awww could not set $output"
        fi
    done < <(outputs)

    idx=$(( idx + 1 ))
    echo "$idx" > "$STATE_FILE"
    nap "$INTERVAL"
done
