#!/usr/bin/env bash
# Bump a flake input that flake.nix pins to an exact commit, which
# `nix flake update` never moves. Used by .github/workflows/update.yml.
#
#   scripts/update-pin.sh <name>          edit flake.nix and relock that input
#   DRY_RUN=1 scripts/update-pin.sh <name>  only report what would change
#
# Tag-tracked pins move to the newest stable release tag (no pre-releases);
# branch-tracked pins move to the branch head. Results go to $GITHUB_OUTPUT
# when set (changed, old, new), otherwise to stdout.
set -euo pipefail
cd "$(dirname "$0")/.."

name=${1:?usage: update-pin.sh <strata|crane|fenix|nixpkgs-apps>}
case "$name" in
  strata) input=strata repo=lgse/strata mode=tag ;;
  crane) input=crane repo=ipetkov/crane mode=tag ;;
  fenix) input=fenix repo=nix-community/fenix mode=branch ref=main ;;
  nixpkgs-apps) input=nixpkgs-apps repo=NixOS/nixpkgs mode=branch ref=nixos-unstable ;;
  *) echo "unknown pin: $name" >&2; exit 2 ;;
esac
remote="https://github.com/$repo.git"

# The line holding this input's URL: `<input>.url = "..."`, or the first
# `url = "..."` inside `<input> = { ... }`.
line=$(awk -v inp="$input" '
  $0 ~ "^[[:space:]]*" inp "\\.url[[:space:]]*=" { print NR; exit }
  $0 ~ "^[[:space:]]*" inp "[[:space:]]*=[[:space:]]*\\{" { block = 1; next }
  block && /url[[:space:]]*=/ { print NR; exit }
' flake.nix)
[ -n "$line" ] || { echo "no url line for input $input" >&2; exit 1; }
old_rev=$(sed -n "${line}p" flake.nix | grep -oE "github:$repo/[0-9a-f]{40}" | cut -d/ -f3)
[ -n "$old_rev" ] || { echo "input $input is not pinned to a commit of $repo" >&2; exit 1; }

if [ "$mode" = tag ]; then
  tag=$(git ls-remote --tags --refs "$remote" | awk '{ sub("refs/tags/", "", $2); print $2 }' \
    | grep -E '^v?[0-9]+(\.[0-9]+)*$' | sort -V | tail -n 1)
  [ -n "$tag" ] || { echo "no release tags in $repo" >&2; exit 1; }
  # Annotated tags point at a tag object; ^{} is the commit it names. A pin
  # may hold either, so either one counts as already being at this tag.
  tag_object=$(git ls-remote "$remote" "refs/tags/$tag" | cut -f1)
  new_rev=$(git ls-remote "$remote" "refs/tags/$tag^{}" | cut -f1)
  [ -n "$new_rev" ] || new_rev=$tag_object
  if [ "$old_rev" = "$tag_object" ]; then new_rev=$old_rev; fi
  old_label=$(sed -n "${line}p" flake.nix | grep -oE '# v?[0-9][0-9.]*' | tr -d '# ' || true)
  old_label=${old_label:-${old_rev:0:12}}
  new_label=$tag
else
  new_rev=$(git ls-remote "$remote" "refs/heads/$ref" | cut -f1)
  old_label=${old_rev:0:12}
  new_label=${new_rev:0:12}
fi
[ -n "$new_rev" ] || { echo "could not resolve the new revision of $repo" >&2; exit 1; }

out() { if [ -n "${GITHUB_OUTPUT:-}" ]; then echo "$1" >> "$GITHUB_OUTPUT"; else echo "$1"; fi; }
if [ "$new_rev" = "$old_rev" ]; then
  echo "$name: up to date at $old_label"
  out changed=false
  exit 0
fi
echo "$name: $old_label ($old_rev) -> $new_label ($new_rev)"
out changed=true
out "old=$old_label"
out "new=$new_label"
[ -z "${DRY_RUN:-}" ] || exit 0

sed -i "${line}s/$old_rev/$new_rev/" flake.nix
if [ "$mode" = tag ]; then
  if sed -n "${line}p" flake.nix | grep -qE '# v?[0-9][0-9.]*'; then
    sed -i -E "${line}s/# v?[0-9][0-9.]*/# $tag/" flake.nix
  else
    sed -i "${line}s/\$/ # $tag/" flake.nix
  fi
fi
nix flake lock
