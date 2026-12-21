# nix-cache-projects: build every flake of my GitHub owners as it changes and
# push the builds to nix.desu.re (modules/nix-cache-projects.nix runs it).
#
# Environment (set by the unit):
#   CREDENTIALS_DIRECTORY  token   (Attic: private workstations only)
#                          github  (a nix.conf line: access-tokens = github.com/OWNER=TOKEN ...)
#   STATE_DIRECTORY        rev/<owner>/<repo>: the last commit dealt with
#   RUNTIME_DIRECTORY      scratch (mode 0700)
#   CACHE_DIRECTORY        HOME (Nix's fetcher and eval caches)
#   ATTIC_SERVER OWNERS EXCLUDE SYSTEM OUTPUTS_NIX
#
# A failed build is reported and not tried again until the next commit; a
# failure to reach GitHub or to push fails the run (and alerts), and the
# repository is tried again next time.

creds=$CREDENTIALS_DIRECTORY
state=$STATE_DIRECTORY
run=$RUNTIME_DIRECTORY
export HOME=$CACHE_DIRECTORY XDG_CONFIG_HOME=$run
export NIX_USER_CONF_FILES="$creds/github"
umask 077
attic login --set-default local "$ATTIC_SERVER" "$(cat "$creds/token")" >/dev/null

# --- GitHub's API, with the owner's token (the access-tokens line's
# github.com/OWNER entry, else its bare github.com one). The token reaches
# curl through a file, never its command line.
hdr=$run/headers
mkdir -p "$hdr"
entries=()
read -ra entries < <(sed -n 's/^[[:space:]]*access-tokens[[:space:]]*=//p' "$creds/github") || true
for kv in "${entries[@]}"; do
  key=${kv%%=*}
  key=${key#github.com}
  key=${key#/}
  case $key in */*) continue ;; esac # owner/repo entries: Nix uses them, the listing does not
  [ -n "$key" ] || key=_
  printf 'Authorization: Bearer %s\n' "${kv#*=}" >"$hdr/${key,,}"
done
auth() { # owner -> the header file to use, if any
  if [ -e "$hdr/${1,,}" ]; then echo "$hdr/${1,,}"; elif [ -e "$hdr/_" ]; then echo "$hdr/_"; fi
}
api() { # owner path -> the JSON body (fails on any HTTP error)
  local h
  h=$(auth "$1")
  curl -fsS --retry 3 --max-time 60 -H 'Accept: application/vnd.github+json' \
    ${h:+-H "@$h"} "https://api.github.com$2"
}
status() { # owner path -> the HTTP status alone
  local h
  h=$(auth "$1")
  curl -sS --retry 3 --max-time 60 -o /dev/null -w '%{http_code}' -H 'Accept: application/vnd.github+json' \
    ${h:+-H "@$h"} "https://api.github.com$2"
}

# --- Every repository, archived ones aside: name, visibility, default branch.
repos=$run/repos.tsv
: >"$repos"
for owner in $OWNERS; do
  # Installation tokens cannot use /user/repos. Never fall back to anonymous discovery.
  [ -s "$hdr/${owner,,}" ] || { echo "Missing installation for $owner"; exit 1; }
  page=1
  while :; do
    out=$(api "$owner" "/installation/repositories?per_page=100&page=$page" | jq -ce '.repositories | arrays')
    [ "$(jq length <<<"$out")" -gt 0 ] || break
    jq -r --arg o "${owner,,}" '.[]
      | select((.owner.login | ascii_downcase) == $o and (.archived or .disabled or .fork | not) and (.size > 0))
      | [.pushed_at, .full_name, .default_branch] | @tsv' \
      <<<"$out" >>"$repos"
    page=$((page + 1))
  done
done
sort -ru "$repos" -o "$repos"
# A request only changes the order of the GitHub App allowlist.
preferred=$(head -c 200 /run/hub-warm || true)
if [[ $preferred == */* ]]; then
  awk -F '\t' -v p="$preferred" 'tolower($2)==p' "$repos" >"$run/ordered"
  awk -F '\t' -v p="$preferred" 'tolower($2)!=p' "$repos" >>"$run/ordered"
  mv "$run/ordered" "$repos"
fi
echo "$(wc -l <"$repos") installed repositories"
excluded() { # owner/repo or owner/repo#category.name (case does not matter)
  local e
  for e in $EXCLUDE; do [ "${e,,}" = "${1,,}" ] && return 0; done
  return 1
}

# Build a flake's outputs, then push the build closure of all of them: the
# outputs and every intermediate derivation that exists (dependency builds,
# vendored sources), so the next build after a small change downloads them.
# Returns 1 if a build failed, 2 if GitHub or the push failed (try again).
# An evaluation that failed for want of a download is tried again next run;
# any other failure waits for the next commit.
transient() { grep -qiE 'unable to download|HTTP error|resolve host|timed out|connection (reset|refused)|rate limit' "$run/err"; }

build() { # repo flakeref cache
  local repo=$1 ref=$2 cache=$3 outputs line attr drv drvs=() rc=0
  # The ref includes the exact commit. No access to the caller environment.
  if ! outputs=$(nix eval --json --expr "($(cat "$OUTPUTS_NIX")) \"$ref\" \"$SYSTEM\"" 2>"$run/err"); then
    echo "   does not evaluate:"
    tail -n 5 "$run/err" | sed 's/^/     /'
    if transient; then return 2; fi
    return 1
  fi
  while read -r line <&4; do
    attr=${line#*.}
    if excluded "$repo#$line"; then
      echo "   $line: excluded"
      continue
    fi
    attr="${line%%.*}.$SYSTEM.\"$attr\""
    if ! drv=$(nix path-info --derivation "$ref#$attr" 2>"$run/err"); then
      echo "   $line: does not evaluate"
      tail -n 3 "$run/err" | sed 's/^/     /'
      if transient; then return 2; fi
      rc=1
      continue
    fi
    drvs+=("$drv")
    if nix build --builders "" --cores 2 --max-jobs 1 --no-write-lock-file --no-link --keep-going "$ref#$attr" 2>"$run/err"; then
      echo "   $line: ok"
    else
      echo "   $line: FAILED"
      tail -n 5 "$run/err" | sed 's/^/     /'
      rc=1
    fi
  done 4< <(jq -r '["devShells","packages"][] as $c | .[$c][] | "\($c).\(.)"' <<<"$outputs")
  [ "${#drvs[@]}" -gt 0 ] || return "$rc"
  # Only paths that exist: a failed build leaves its outputs missing. Paths
  # cache.nixos.org has are skipped by Attic.
  nix-store --query --requisites --include-outputs "${drvs[@]}" |
    grep -v '\.drv$' |
    while read -r p; do if [ -e "$p" ]; then echo "$p"; fi; done >"$run/paths"
  echo "   pushing $(wc -l <"$run/paths") paths to $cache (most are there already)"
  if ! attic push --no-closure --stdin "local:$cache" <"$run/paths" >"$run/push" 2>&1; then
    echo "   PUSH FAILED:"
    tail -n 5 "$run/push" | sed 's/^/     /'
    return 2
  fi
  return "$rc"
}

# --- Each repository whose default branch moved since last time.
failed=()
broken=()
while IFS=$'\t' read -r _ repo branch <&3; do
  # The App credentials are valid for one hour. Resume with fresh ones next tick.
  if (( SECONDS > 2100 )); then echo "Continuing next run"; break; fi
  key=${repo,,}
  excluded "$key" && continue
  owner=${repo%%/*}
  if ! rev=$(api "$owner" "/repos/$repo/branches/$branch" | jq -er .commit.sha); then
    failed+=("$repo(github)")
    continue
  fi
  done_file=$state/rev/$key
  if [ "$(cat "$done_file" 2>/dev/null)" = "$rev" ]; then
    [ "$key" = "$preferred" ] && [ /run/hub-warm -nt "$done_file" ] || continue
  fi
  mkdir -p "$(dirname "$done_file")"
  # The flake at the root, and a second one in nix/ (a repository whose
  # development shells live apart from its package, as desicebreak/icebreak's
  # do), each built and pushed on its own.
  dirs=()
  for dir in "" nix; do
    case $(status "$owner" "/repos/$repo/contents/${dir:+$dir/}flake.nix?ref=$rev") in
      200) dirs+=("$dir") ;;
      404) ;; # no flake there (at this commit)
      *) dirs=(fail); break ;;
    esac
  done
  if [ "${dirs[0]-}" = fail ]; then failed+=("$repo(github)"); continue; fi
  if [ "${#dirs[@]}" -eq 0 ]; then echo "$rev" >"$done_file"; continue; fi
  rc=0
  for dir in "${dirs[@]}"; do
    ref="github:$repo/$rev${dir:+?dir=$dir}"
    cache=workstations
    echo "== $repo${dir:+ ($dir/)} ${rev:0:12} -> $cache"
    one=0
    build "$repo${dir:+/$dir}" "$ref" "$cache" || one=$?
    # A fetch or push failure (retried next run) outweighs a failed build.
    if [ "$one" -gt 1 ] || { [ "$one" -eq 1 ] && [ "$rc" -eq 0 ]; }; then rc=$one; fi
  done
  case $rc in
    0) echo "$rev" >"$done_file" ;;
    1) echo "$rev" >"$done_file"; broken+=("$repo") ;;
    *) failed+=("$repo(fetch/push)") ;; # tried again next run
  esac
done 3<"$repos"

[ "${#broken[@]}" -eq 0 ] || echo "builds that failed (not retried until the next commit): ${broken[*]}"
if [ "${#failed[@]}" -gt 0 ]; then
  echo "could not finish (retried next run): ${failed[*]}"
  exit 1
fi
