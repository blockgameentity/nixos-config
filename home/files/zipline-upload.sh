    name=$(basename "$file")
    [ -f "$file" ] || fail "$name is not a file"
    size=$(stat -c %s "$file")
    type=$(file --brief --mime-type "$file")
# zipline-upload - upload files to Zipline on desu (i.desu.re), copy the links.
#
#   zipline-upload [--expires DURATION] FILE...
#
# DURATION is "never" (the default: a permanent link) or anything Zipline's
# x-zipline-deletes-at header takes, such as 1h, 1d, 7d or 30d; Zipline deletes
# the file itself when it expires. Used by screenshot.sh and by Strata's
# right-click actions (home/wayfire.nix), and fine from a terminal.
#
# Files up to SINGLE_MAX go up in one request. Bigger ones use Zipline's chunked
# upload (POST /api/upload/partial, 64 MiB per request), because Cloudflare,
# which fronts i.desu.re, refuses request bodies over 100 MB. Anything over
# zipline_max is refused up front: it must match FILES_MAX_FILE_SIZE in
# modules/hosting.nix. A failed chunk ends the upload; run it again to retry.
#
# The API token is a secret, so it is read at run time from
# ~/.config/zipline/token (Zipline: Settings, User, Token) and handed to curl
# through a pipe: never on a command line, in the environment or in the store.
#
# Links are copied newline-separated, and a notification offers to open them.

zipline_url="${ZIPLINE_URL:-https://i.desu.re}"
token_file="${ZIPLINE_TOKEN_FILE:-${XDG_CONFIG_HOME:-$HOME/.config}/zipline/token}"
single_max=$((90 * 1024 * 1024))
chunk_mib=64
zipline_max=$((500 * 1024 * 1024 * 1024))

expires=never
if [ "${1:-}" = --expires ]; then
    expires="${2:?--expires needs a duration}"
    shift 2
fi
[ $# -gt 0 ] || { echo "usage: zipline-upload [--expires DURATION] FILE..." >&2; exit 2; }

notify() { notify-send --app-name=Zipline "$@"; }
fail() {
    echo "zipline-upload: $1" >&2
    notify --urgency=critical "Upload failed" "$1"
    exit 1
}

[ -r "$token_file" ] || fail "No Zipline token in ${token_file/#$HOME/\~}"
token=$(tr -d '[:space:]' <"$token_file")

run_dir=$(mktemp -d "${XDG_RUNTIME_DIR:-/tmp}/zipline-upload.XXXXXX")
trap 'rm -rf "$run_dir"' EXIT

# POST to Zipline with the shared headers; extra headers come as arguments.
# Prints the JSON reply; fails with Zipline's message on an HTTP error.
post() {
    local path="$1" form="$2"
    shift 2
    local reply
    if ! reply=$(curl --silent --show-error --fail-with-body --max-time 600 \
        --header @<(printf 'authorization: %s\n' "$token") \
        --header "x-zipline-deletes-at: $expires" \
        --header "x-zipline-original-name: true" \
        "$@" --form "$form" "$zipline_url$path" 2>&1); then
        fail "$(jq -r '.error // .message // empty' <<<"$reply" 2>/dev/null || true) $(head -c 300 <<<"$reply")"
    fi
    printf '%s' "$reply"
}

# Uploads one file, prints its link.
upload() {
    local file="$1" name size type reply token_p="" start=0 index=0 end last chunk progress_id=""
    name=$(basename "$file")
    [ -f "$file" ] || fail "$name is not a file"
    size=$(stat -c %s "$file")
    type=$(file --brief --mime-type "$file")
    [ "$size" -le "$zipline_max" ] || fail "$name is $(numfmt --to=iec "$size"), over Zipline's $(numfmt --to=iec "$zipline_max") limit"

    if [ "$size" -le "$single_max" ]; then
        reply=$(post /api/upload "file=@$file;type=$type;filename=$name")
    else
        chunk="$run_dir/chunk"
        progress_id=$(notify --print-id --hint=int:value:0 "Uploading $name" "$(numfmt --to=iec "$size")")
        while [ "$start" -lt "$size" ]; do
            dd if="$file" of="$chunk" bs=1M skip=$((index * chunk_mib)) count="$chunk_mib" \
                iflag=fullblock status=none
            end=$((start + $(stat -c %s "$chunk") - 1))
            last=false
            [ "$end" -eq $((size - 1)) ] && last=true
            local -a headers=(
                --header "content-range: bytes $start-$end/$size"
                --header "x-zipline-p-filename: $name"
                --header "x-zipline-p-content-type: $type"
                --header "x-zipline-p-content-length: $size"
                --header "x-zipline-p-lastchunk: $last"
            )
            [ -n "$token_p" ] && headers+=(--header "x-zipline-p-token: $token_p")
            reply=$(post /api/upload/partial "file=@$chunk;type=application/octet-stream;filename=$name" "${headers[@]}")
            token_p=$(jq -r '.partialToken // empty' <<<"$reply")
            start=$((end + 1))
            index=$((index + 1))
            notify --replace-id="$progress_id" --hint=int:value:$((start * 100 / size)) \
                "Uploading $name" "$(numfmt --to=iec "$start") of $(numfmt --to=iec "$size")" >/dev/null
        done
    fi
    jq -er '.files[0].url' <<<"$reply" || fail "Zipline sent no link for $name: $(head -c 300 <<<"$reply")"
}

links=()
for file in "$@"; do
    links+=("$(upload "$file")") || exit 1
done

printf '%s\n' "${links[@]}" | wl-copy --trim-newline
printf '%s\n' "${links[@]}"

when="Permanent"
[ "$expires" = never ] || when="Expires in $expires"
summary="Uploaded $(basename "$1")"
[ $# -gt 1 ] && summary="Uploaded $# files"
action=$(notify --expire-time=8000 --action=open=Open \
    "$summary" "$when. Link copied: ${links[0]}$([ $# -gt 1 ] && echo " (+$(($# - 1)) more)")") || true
if [ "$action" = open ]; then
    for link in "${links[@]}"; do xdg-open "$link"; done
fi
