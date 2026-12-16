#!/usr/bin/env bash
# Move a container image pinned by digest to what its tracked tag points at
# now. Used by .github/workflows/update.yml; needs skopeo on PATH.
#
#   scripts/update-image.sh <name>            edit the pin
#   DRY_RUN=1 scripts/update-image.sh <name>  only report what would change
#
# Pins use the registry's (multi-arch) manifest digest, the same value
# `podman inspect` reports as ImageDigest. Authentik follows its newest stable
# release (YYYY.M.P); the others follow a fixed tag, picking up its patch
# releases. Results go to $GITHUB_OUTPUT when set (changed, old, new, notes).
set -euo pipefail
cd "$(dirname "$0")/.."

name=${1:?usage: update-image.sh <mongo|redis|overleaf|authentik|bifrost>}
case "$name" in
  mongo) file=hosts/desu/local.nix image=docker.io/library/mongo match=docker.io/library/mongo tag=7.0 ;;
  redis) file=hosts/desu/local.nix image=docker.io/library/redis match=docker.io/library/redis tag=7.4-alpine ;;
  overleaf) file=hosts/desu/local.nix image=docker.io/rigon/sharelatex-full match=rigon/sharelatex-full tag=latest-shell-escape ;;
  bifrost) file=hosts/desu/local.nix image=docker.io/kartoffelchipss/bifrost match=docker.io/kartoffelchipss/bifrost tag=latest ;;
  authentik) file=modules/hosting.nix image=ghcr.io/goauthentik/server match=ghcr.io/goauthentik/server tag= ;;
  *) echo "unknown image: $name" >&2; exit 2 ;;
esac

old=$(grep -oE "\"$match@sha256:[0-9a-f]{64}\"" "$file" | grep -oE '[0-9a-f]{64}')
[ "$(printf '%s\n' "$old" | grep -c .)" = 1 ] || { echo "expected one $match pin in $file" >&2; exit 1; }

notes=""
if [ "$name" = authentik ]; then
  old_version=$(grep -oE 'Authentik [0-9]{4}\.[0-9]+\.[0-9]+' "$file" | head -n 1 | cut -d' ' -f2)
  tag=$(skopeo list-tags "docker://$image" | jq -r '.Tags[]' \
    | grep -E '^[0-9]{4}\.[0-9]+\.[0-9]+$' | sort -V | tail -n 1)
  [ -n "$tag" ] || { echo "no release tags for $image" >&2; exit 1; }
  if [ "$tag" = "$old_version" ]; then
    echo "$name: up to date at $tag"
    if [ -n "${GITHUB_OUTPUT:-}" ]; then echo changed=false >> "$GITHUB_OUTPUT"; fi
    exit 0
  fi
  old_label=$old_version
  new_label=$tag
  notes="Release notes: https://docs.goauthentik.io/docs/releases/${tag%.*}"
fi

manifest=$(mktemp)
trap 'rm -f "$manifest"' EXIT
skopeo inspect --raw "docker://$image:$tag" > "$manifest"
new=$(skopeo manifest-digest "$manifest" | cut -d: -f2)
[ -n "$new" ] || { echo "could not read the digest of $image:$tag" >&2; exit 1; }
if [ "$name" != authentik ]; then
  old_label="$tag@${old:0:12}"
  new_label="$tag@${new:0:12}"
fi

out() { if [ -n "${GITHUB_OUTPUT:-}" ]; then echo "$1" >> "$GITHUB_OUTPUT"; else echo "$1"; fi; }
if [ "$new" = "$old" ]; then
  echo "$name: up to date ($tag)"
  out changed=false
  exit 0
fi
echo "$name: $old_label -> $new_label"
out changed=true
out "old=$old_label"
out "new=$new_label"
out "notes=$notes"
[ -z "${DRY_RUN:-}" ] || exit 0

sed -i "s|$match@sha256:$old|$match@sha256:$new|" "$file"
if [ "$name" = authentik ]; then
  sed -i "s/Authentik $old_version /Authentik $tag /" "$file"
fi
