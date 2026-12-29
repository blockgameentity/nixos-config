# github-sync - keep every repository the same on GitHub and Forgejo,
# whichever of the two was pushed to. Run every few minutes by github-sync.timer
# (modules/forgejo.nix); github-mirror creates the repositories.
#
# For each branch and tag, compared with what the last run left on both sides
# (refs/synced in this service's own bare clone):
#   - one side is ahead: the other is fast-forwarded,
#   - it is new on one side: it is created on the other,
#   - one side deleted it and the other has not moved: it is deleted there too, except
#     the default branch, and never when a side has lost all its branches,
#   - both sides moved apart, or history was rewritten: NOTHING is changed. It is logged
#     and the unit fails, until the two are merged by hand and pushed.
# No push is ever forced, so a commit that exists on either side is never lost.
#
# Archived repositories stay pull mirrors: GitHub refuses pushes to them. Issues and pull
# requests are not synchronised.
#
# Secrets: the credentials of github-mirror.sh, whose GitHub tokens also need Contents and
# Workflows read and write.

log() { printf '%s\n' "$*" >&2; }

# sync_repo NAME DEFAULT_BRANCH: works in the current bare repository, which has the
# remotes `github` and `forgejo`. Returns 1 if anything needs a person.
sync_repo() {
    local name="$1" default="$2" problems=0 side ref g f s kind lost=""
    for side in github forgejo; do
        git fetch --quiet --prune --no-tags --no-write-fetch-head "$side" \
            "+refs/heads/*:refs/$side/heads/*" "+refs/tags/*:refs/$side/tags/*" || {
            log "$name: cannot fetch from $side"
            return 1
        }
        # An emptied side is an accident or an outage, not a wish to delete everything.
        if [ -z "$(git for-each-ref --count=1 "refs/$side/heads")" ]; then lost="$side"; fi
    done

    while read -r ref; do
        g=$(git rev-parse --quiet --verify "refs/github/$ref" || true)
        f=$(git rev-parse --quiet --verify "refs/forgejo/$ref" || true)
        s=$(git rev-parse --quiet --verify "refs/synced/$ref" || true)
        kind="${ref%%/*}"
        if [ "$g" = "$f" ]; then
            if [ -z "$g" ]; then
                git update-ref -d "refs/synced/$ref"
            elif [ "$g" != "$s" ]; then
                git update-ref "refs/synced/$ref" "$g"
            fi
        elif [ -z "$g" ]; then
            one_sided forgejo github "$f" || problems=1
        elif [ -z "$f" ]; then
            one_sided github forgejo "$g" || problems=1
        elif [ "$kind" = heads ] && git merge-base --is-ancestor "$g" "$f"; then
            put github "$f" || problems=1
        elif [ "$kind" = heads ] && git merge-base --is-ancestor "$f" "$g"; then
            put forgejo "$g" || problems=1
        else
            log "$name: $ref differs: GitHub ${g:0:10}, Forgejo ${f:0:10}; merge by hand"
            problems=1
        fi
    done < <(git for-each-ref --format='%(refname)' refs/github refs/forgejo refs/synced |
        cut -d/ -f3- | sort -u)
    return "$problems"
}

# one_sided HAS LACKS SHA: $ref exists on one side only. Uses sync_repo's variables.
one_sided() {
    local has="$1" lacks="$2" sha="$3"
    if [ "$s" != "$sha" ] || [ "$ref" = "heads/$default" ]; then
        put "$lacks" "$sha"
    elif [ -n "$lost" ]; then
        log "$name: $lost has no branches at all; $ref is kept on $has"
        return 1
    # The lease makes the deletion fail if somebody pushed to it in the meantime.
    elif git push --quiet --force-with-lease="refs/$ref:$sha" "$has" ":refs/$ref"; then
        git update-ref -d "refs/synced/$ref"
        log "$name: $ref deleted on $has, as on $lacks (was $sha)"
    else
        log "$name: could not delete $ref on $has"
        return 1
    fi
}

# put SIDE SHA: fast-forward or create $ref there.
put() {
    local side="$1" sha="$2" from=forgejo
    [ "$side" = github ] || from=github
    if git grep --quiet 'filter=lfs' "$sha" -- .gitattributes '**/.gitattributes' 2>/dev/null; then
        if ! git lfs fetch "$from" "$sha" >/dev/null || ! git lfs push "$side" "$sha" >/dev/null; then
            log "$name: could not copy the LFS files of $ref to $side"
            return 1
        fi
    fi
    if git push --quiet "$side" "$sha:refs/$ref"; then
        git update-ref "refs/synced/$ref" "$sha"
        log "$name: $ref -> $side ${sha:0:10}"
    else
        log "$name: $side refused $ref ${sha:0:10}"
        return 1
    fi
}

# adopt: a repository that was a read-only pull mirror until now has nothing of its own, so
# what differs is only the mirror lagging behind; bring it level with GitHub first.
adopt() {
    git fetch --quiet --prune --no-tags --no-write-fetch-head github \
        "+refs/heads/*:refs/github/heads/*" "+refs/tags/*:refs/github/tags/*" &&
        [ -n "$(git for-each-ref --count=1 refs/github/heads)" ] &&
        git push --quiet --force --prune forgejo "refs/github/heads/*:refs/heads/*" "refs/github/tags/*:refs/tags/*"
}

# The tests source the functions above.
if [ -n "${GITHUB_SYNC_LIB:-}" ]; then return 0; fi

creds="${CREDENTIALS_DIRECTORY:?run me from github-sync.service}"
state="${STATE_DIRECTORY:?run me from github-sync.service}"
api="${FORGEJO_API:-http://127.0.0.1:3030/api/v1}"
forge="${api%/api/v1}"
read -ra owners <<<"${MIRROR_OWNERS:?no owners configured}"

secret() { tr -d '[:space:]' <"$creds/github-mirror_$1"; }
fj() {
    curl --fail --silent --show-error --max-time 120 --request "$1" \
        --header @<(printf 'authorization: token %s\n' "$(secret forgejo.token)") "$api$2"
}
gh() {
    curl --fail --silent --show-error --max-time 60 \
        --header @<(printf 'authorization: Bearer %s\n' "$(tr -d '[:space:]' <"$GITHUB_TOKEN_FILE")") "https://api.github.com$1"
}
# pages COMMAND.. URL: a paged listing, one JSON object a line. Fails if any page does, so an
# expired token is an error and not an owner without repositories.
pages() {
    local page=1 out
    while :; do
        out=$("${@:1:$#-1}" "${!#}&page=$page") || return 1
        [ "$(jq length <<<"$out")" -gt 0 ] || return 0
        jq -c '.[]' <<<"$out"
        page=$((page + 1))
    done
}
# Git asks these helpers, so no token is ever in an argument or in a repository's config.
export HOME="$state" GIT_TERMINAL_PROMPT=0 GIT_CONFIG_NOSYSTEM=1
cat >"$state/.gitconfig" <<EOF
[credential "https://github.com"]
    helper = "!f() { echo username=x-access-token; echo password=\$(tr -d '[:space:]' <\"\$GITHUB_TOKEN_FILE\"); }; f"
[credential "$forge"]
    helper = "!f() { echo username=x-access-token; echo password=\$(tr -d '[:space:]' <\"$creds/github-mirror_forgejo.token\"); }; f"
# Forgejo links LFS files at its onion address. Those requests go to its loopback port as if
# it were a proxy, not over Tor. (git-lfs does not apply insteadOf to the verify link.)
[http "http://$(cat "$creds/onion")"]
    proxy = $forge
[gc]
    auto = 2000
EOF

failures=0
for owner in "${owners[@]}"; do
    GITHUB_TOKEN_FILE="$creds/github-mirror_$owner.token"
    [ -r "$GITHUB_TOKEN_FILE" ] || GITHUB_TOKEN_FILE="$creds/github-mirror_github.token"
    [ -r "$GITHUB_TOKEN_FILE" ] || { log "$owner: no GitHub token"; failures=$((failures + 1)); continue; }
    export GITHUB_TOKEN_FILE

    listing="/orgs/$owner/repos?type=all"
    [ "$owner" != "${GITHUB_USER:-}" ] || listing="/user/repos?affiliation=owner"
    if ! repos=$(pages gh "$listing&per_page=100") ||
        ! there=$(pages fj GET "/orgs/$owner/repos?limit=50"); then
        log "$owner: cannot list the repositories"
        failures=$((failures + 1))
        continue
    fi

    while read -r repo; do
        name=$(jq -r .name <<<"$repo")
        mine=$(jq -c --arg n "$name" 'select((.name | ascii_downcase) == ($n | ascii_downcase))' <<<"$there")
        # Not there yet: github-mirror creates it.
        [ -n "$mine" ] || continue
        dir="$state/repos/$owner/$name.git"

        # Only what either side says moved since the last good run, and everything once a day.
        stamp="$(date +%F) $(jq -r '"\(.pushed_at) \(.default_branch)"' <<<"$repo") $(jq -r .updated_at <<<"$mine")"
        if [ ! -d "$dir" ]; then
            git init --quiet --bare "$dir"
            git -C "$dir" remote add github "https://github.com/$owner/$name.git"
            git -C "$dir" remote add forgejo "$forge/$owner/$name.git"
        fi
        if [ "$(jq -r .mirror <<<"$mine")" = true ]; then
            touch "$dir/adopt"
            fj POST "/repos/$owner/$name/convert" >/dev/null || {
                log "$owner/$name: could not turn the pull mirror into a repository"
                failures=$((failures + 1))
                continue
            }
            log "$owner/$name: now a normal repository on Forgejo"
        elif [ -r "$dir/done" ] && [ "$(cat "$dir/done")" = "$stamp" ]; then
            continue
        fi
        # Kept until it worked, or an old mirrored branch would count as new on Forgejo.
        if [ -e "$dir/adopt" ]; then
            if (cd "$dir" && adopt); then
                rm "$dir/adopt"
            elif [ -n "$(git -C "$dir" ls-remote --heads github 2>/dev/null)" ]; then
                log "$owner/$name: could not bring Forgejo level with GitHub, retried next run"
                failures=$((failures + 1))
                continue
            fi
        fi
        if (cd "$dir" && sync_repo "$owner/$name" "$(jq -r .default_branch <<<"$repo")"); then
            printf '%s\n' "$stamp" >"$dir/done"
        else
            rm -f "$dir/done"
            failures=$((failures + 1))
        fi
    done < <(jq -c 'select(.archived | not) | {name, pushed_at, default_branch}' <<<"$repos")
done

if [ "$failures" -gt 0 ]; then
    log "$failures repositories need attention, see above"
    exit 1
fi
