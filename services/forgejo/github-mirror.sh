# github-mirror - make sure every GitHub repository of the configured owners has
# a pull mirror in Forgejo (git.desu.re). Run daily by github-mirror.timer
# (modules/forgejo.nix); Forgejo itself then keeps each mirror in sync.
#
# Per owner (GitHub user or organization, from $MIRROR_OWNERS) it lists every
# repository the token can read - public, private, forks and archived ones - and
#   - creates a Forgejo organization of the same name if there is none,
#   - creates a missing mirror there (code, branches, tags and LFS; GitHub
#     issues and pull requests are not mirrored),
#   - keeps the mirror's visibility equal to GitHub's: a private repository is
#     never public on git.desu.re, and turning one private on GitHub hides the
#     mirror on the next run.
# Nothing is ever deleted: a repository removed from GitHub keeps its mirror.
#
# Secrets come from systemd credentials (LoadCredential of the directory
# /var/lib/secrets/github-mirror), never from the environment or the store:
#   forgejo.token   Forgejo access token of the admin user; scopes
#                   write:organization, write:repository, read:user
#   <owner>.token   GitHub fine-grained token for that owner (all repositories,
#                   Contents and Metadata read-only), or
#   github.token    one token for every owner without its own
# The GitHub token is also what Forgejo stores to fetch a private repository.

creds="${CREDENTIALS_DIRECTORY:?run me from github-mirror.service}"
forgejo="${FORGEJO_API:-http://127.0.0.1:3030/api/v1}"
interval="${MIRROR_INTERVAL:-8h0m0s}"
read -ra owners <<<"${MIRROR_OWNERS:?no owners configured}"

secret() { tr -d '[:space:]' <"$creds/github-mirror_$1"; }
fj_token=$(secret forgejo.token)

log() { printf '%s\n' "$*" >&2; }

# Forgejo API: method, path, optional JSON body. Sets $reply and the HTTP
# $status as globals (a command substitution would swallow them), so callers
# can tell "missing" from "broken".
reply="" status=""
fj() {
    local method="$1" path="$2" body="${3:-}" out
    out=$(curl --silent --show-error --max-time 600 --request "$method" \
        --header @<(printf 'authorization: token %s\n' "$fj_token") \
        --header 'content-type: application/json' \
        --write-out '\n%{http_code}' ${body:+--data "$body"} "$forgejo$path")
    status="${out##*$'\n'}"
    reply="${out%$'\n'*}"
}

# GitHub API GET with the owner's token, following every page; one JSON
# object per line.
gh_pages() {
    local token="$1" url="$2" page=1 out
    while :; do
        out=$(curl --fail --silent --show-error --max-time 60 \
            --header @<(printf 'authorization: Bearer %s\n' "$token") \
            --header 'accept: application/vnd.github+json' \
            --header 'x-github-api-version: 2022-11-28' \
            "$url&per_page=100&page=$page")
        [ "$(jq length <<<"$out")" -gt 0 ] || break
        jq -c '.[]' <<<"$out"
        page=$((page + 1))
    done
}

failures=0
for owner in "${owners[@]}"; do
    if [ -r "$creds/github-mirror_$owner.token" ]; then
        token=$(secret "$owner.token")
    elif [ -r "$creds/github-mirror_github.token" ]; then
        token=$(secret github.token)
    else
        log "$owner: no GitHub token (github-mirror/$owner.token or github.token), skipped"
        failures=$((failures + 1))
        continue
    fi

    if ! kind=$(curl --fail --silent --show-error --max-time 60 \
        --header @<(printf 'authorization: Bearer %s\n' "$token") \
        "https://api.github.com/users/$owner" | jq -r .type); then
        log "$owner: GitHub lookup failed"
        failures=$((failures + 1))
        continue
    fi
    if [ "$kind" = User ]; then
        listing="https://api.github.com/user/repos?affiliation=owner"
    else
        listing="https://api.github.com/orgs/$owner/repos?type=all"
    fi

    fj GET "/orgs/$owner"
    if [ "$status" = 404 ]; then
        fj POST /orgs "$(jq -nc --arg o "$owner" '{username: $o, visibility: "public"}')"
        if [ "$status" != 201 ]; then
            log "$owner: could not create the Forgejo organization (HTTP $status)"
            failures=$((failures + 1))
            continue
        fi
        log "$owner: created the Forgejo organization"
    fi

    created=0
    total=0
    while read -r repo; do
        total=$((total + 1))
        name=$(jq -r .name <<<"$repo")
        private=$(jq -r .private <<<"$repo")
        fj GET "/repos/$owner/$name"
        if [ "$status" = 200 ]; then
            if [ "$(jq -r .private <<<"$reply")" != "$private" ]; then
                fj PATCH "/repos/$owner/$name" "$(jq -nc --argjson p "$private" '{private: $p}')"
                log "$owner/$name: visibility set to private=$private (HTTP $status)"
            fi
            continue
        fi
        body=$(jq -nc --argjson r "$repo" --arg o "$owner" --arg t "$token" --arg i "$interval" '{
            clone_addr: $r.clone_url, auth_token: $t, service: "github", mirror: true,
            mirror_interval: $i, lfs: true, repo_owner: $o, repo_name: $r.name,
            private: $r.private, description: ($r.description // "")
        }')
        fj POST /repos/migrate "$body"
        if [ "$status" = 201 ]; then
            created=$((created + 1))
            log "$owner/$name: mirrored (private=$private)"
        else
            # Typically an empty repository: there is nothing to clone yet.
            log "$owner/$name: mirror failed (HTTP $status), retried next run"
            failures=$((failures + 1))
        fi
    done < <(gh_pages "$token" "$listing")
    log "$owner: $total repositories on GitHub, $created new mirrors"
done

if [ "$failures" -gt 0 ]; then
    log "$failures problems, see above"
    exit 1
fi
