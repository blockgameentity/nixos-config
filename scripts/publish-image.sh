#!/usr/bin/env bash
# Build the TTML or SPAR image from its flake (at the revision locked in flake.lock),
# push it to our own registry (Forgejo's, private organization `registry`) and
# print the digest reference to pin in hosts/desu/local.nix.
#
#   scripts/publish-image.sh ttml [tag]
#   scripts/publish-image.sh spar [tag]
#
# The push goes over the tailnet straight to desu (port 5000, modules/forgejo.nix):
# through Cloudflare, git.desu.re refuses request bodies over 100 MB, and image
# layers are bigger. The pin names git.desu.re, where desu pulls from; a digest is
# the same wherever the image was pushed.
#
# Needs podman (virtualisation.podman) and the push login, which `hub join` sets
# up from desu's handoff (or by hand, with a Forgejo token that has write:package):
#   podman login --tls-verify=false -u desu desu.taile365fb.ts.net:5000
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
what=${1:-}
tag=${2:-$(date +%Y%m%d-%H%M)}
push_registry=desu.taile365fb.ts.net:5000
pull_registry=git.desu.re

case "$what" in
  ttml) input=ttml; flake=github:blockgameentity/ttml-fixer; name=ttml-fixer ;;
  spar) input=spar; flake=github:O-Blocken/tilbuds-bot;      name=spar-bot ;;
  *) echo "usage: $0 ttml|spar [tag]" >&2; exit 2 ;;
esac
push_repo=$push_registry/registry/$name

command -v podman >/dev/null || { echo "podman not found (enable virtualisation.podman on this machine)" >&2; exit 1; }
podman login --get-login "$push_registry" >/dev/null 2>&1 || {
  echo "not logged in to $push_registry: run 'hub join', or see the comments at the top of this script" >&2; exit 1; }

# Build exactly what the NixOS module in flake.lock was written against.
rev=$(nix eval --raw --impure --expr \
  "(builtins.fromJSON (builtins.readFile $root/flake.lock)).nodes.$input.locked.rev")
echo "building $flake/$rev as $push_repo:$tag"
nix run "$flake/$rev" -- "$push_repo:$tag"

digestfile=$(mktemp)
trap 'rm -f "$digestfile"' EXIT
podman push --tls-verify=false --digestfile "$digestfile" "$push_repo:$tag"
echo
echo "Pin this in hosts/desu/local.nix (desu.images.$what):"
echo "  $pull_registry/registry/$name@$(cat "$digestfile")"
