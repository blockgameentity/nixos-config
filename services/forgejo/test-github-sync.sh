#!/usr/bin/env bash
# Runs github-sync.sh's sync_repo between two local bare repositories.
set -euo pipefail
script=$(realpath "${1:-$(dirname "$0")/github-sync.sh}")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export HOME=$work GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
cd "$work"
git config --global init.defaultBranch main
git init -q --bare github.git
git init -q --bare forgejo.git
git init -q --bare sync.git
git init -q dev
for s in github forgejo; do
    git -C sync.git remote add $s "$work/$s.git"
    git -C dev remote add $s "$work/$s.git"
done
export GITHUB_SYNC_LIB=1
# shellcheck source=/dev/null
source "$script"
sync() { (cd "$work/sync.git" && sync_repo test/repo main) 2>>"$work/log"; }
commit() { git -C dev commit -q --allow-empty -m "$1"; }
at() { git -C "$1.git" rev-parse --quiet --verify "refs/$2" || echo none; }
same() { [ "$(at github "$1")" = "$(at forgejo "$1")" ] && [ "$(at github "$1")" = "${2:-$(at github "$1")}" ]; }
ok() { echo "ok - $1"; }
head() { git -C dev rev-parse HEAD; }

commit one; git -C dev push -q github main; sync; same heads/main "$(head)"; ok "a push to GitHub reaches Forgejo"
commit two; git -C dev push -q forgejo main; sync; same heads/main "$(head)"; ok "a push to Forgejo reaches GitHub"
git -C dev tag v1; git -C dev push -q forgejo v1 main:feature; sync; same tags/v1 "$(head)"; same heads/feature "$(head)"; ok "new branches and tags"
git -C dev push -q github :feature; sync; [ "$(at forgejo heads/feature)" = none ]; ok "a deleted branch is deleted on the other side"
sync; [ "$(at github heads/feature)" = none ]; ok "and does not come back"

git -C dev push -q github main:topic; sync
git -C dev push -q github :topic; git -C dev switch -q -c topic; commit more; git -C dev push -q forgejo topic; new=$(head)
sync; same heads/topic "$new"; ok "a branch deleted on one side but moved on the other survives"

git -C dev switch -q main; commit left; git -C dev push -q github main; left=$(head)
git -C dev reset -q --hard HEAD~1; commit right; git -C dev push -q forgejo main; right=$(head)
if sync; then echo "divergence was not reported"; exit 1; fi
[ "$(at github heads/main)" = "$left" ] && [ "$(at forgejo heads/main)" = "$right" ]; ok "diverged branches are reported and left alone"
git -C dev merge -q --no-edit "$left"; git -C dev push -q forgejo main; sync; same heads/main "$(head)"; ok "a merge resolves it"

git -C dev push -q github :main 2>/dev/null || git -C github.git update-ref -d refs/heads/main
sync; same heads/main "$(head)"; ok "the default branch is never deleted"
for r in $(git -C github.git for-each-ref --format='%(refname)' refs/heads); do git -C github.git update-ref -d "$r"; done
sync || true; [ "$(at forgejo heads/topic)" = "$new" ] && [ "$(at forgejo heads/main)" = "$(head)" ]; ok "an emptied side deletes nothing"

git init -q --bare old.git; git -C dev push -q ../old.git main~1:refs/heads/main main:refs/heads/gone
git -C sync.git remote set-url forgejo "$work/old.git"; git -C dev switch -q --orphan rewritten; commit rewritten
git -C dev push -q --force ../github.git HEAD:main; (cd sync.git && adopt)
[ "$(at old heads/main)" = "$(head)" ] && [ "$(at old heads/gone)" = none ]; ok "a former pull mirror first catches up with rewritten history"
