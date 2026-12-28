#!/usr/bin/env bash
# One-time Overleaf 5.5 -> 6.x data upgrade (docs/overleaf-upgrade.md). Runs as
# overleaf-upgrade.service before the Overleaf containers start, once: the
# marker below ends it. Upstream's order: latest 5.5, binary files into the
# history store, MongoDB 7 -> 8, then 6.x.
#
# Works on its own containers, with no published port, so nobody can log in
# meanwhile. The untouched 5.5 data stays in $ROOT-pre-6; any failure puts it back.
set -euo pipefail

: "${ROOT:=/srv/overleaf}" "${NET:=overleaf}"
: "${MONGO7:?}" "${MONGO8:?}" "${REDIS:?}" "${BRIDGE:?}" "${TARGET:?}"
marker=$ROOT/.upgraded-6
backup=$ROOT-pre-6
state=$ROOT-upgrade-running
mongo=overleaf-upgrade-mongo redis=overleaf-upgrade-redis web=overleaf-upgrade-web

say() { echo "overleaf-upgrade: $*"; }
die() { say "ERROR: $*" >&2; exit 1; }

[ ! -e "$marker" ] || { say "already done"; exit 0; }
if [ ! -e "$ROOT/mongo/WiredTiger" ] && [ ! -e "$state" ]; then
  say "no existing database, nothing to upgrade"
  touch "$marker"
  exit 0
fi

stop_all() {
  podman stop -t 90 "$web" >/dev/null 2>&1 || true
  podman stop -t 60 "$mongo" "$redis" >/dev/null 2>&1 || true
  podman rm -f "$web" "$mongo" "$redis" >/dev/null 2>&1 || true
}
restore() {
  [ -e "$backup/.complete" ] || die "no complete copy in $backup; not touching $ROOT"
  say "putting the 5.5 data back"
  rm -rf "$ROOT.restoring"
  cp -a --reflink=auto "$backup" "$ROOT.restoring"
  rm -f "$ROOT.restoring/.complete"
  rm -rf "$ROOT.failed"
  [ ! -e "$ROOT" ] || mv -T "$ROOT" "$ROOT.failed"
  mv -T "$ROOT.restoring" "$ROOT"
  rm -f "$state"
}
finish() {
  code=$?
  trap - EXIT
  if [ "$code" != 0 ]; then
    podman logs --tail 60 "$web" 2>&1 | sed 's/^/  web: /' || true
    podman logs --tail 15 "$mongo" 2>&1 | cut -c1-400 | sed 's/^/  mongo: /' || true
  fi
  stop_all
  if [ "$code" != 0 ] && [ -e "$state" ]; then restore; fi
  exit "$code"
}
trap finish EXIT
trap 'exit 143' TERM INT

for name in overleaf overleaf-mongo overleaf-redis; do
  [ -z "$(podman ps -q --filter "name=^$name\$")" ] || die "container $name still runs on this data"
done
stop_all
# Power cut or kill in the middle of an earlier run.
[ ! -e "$state" ] || restore

say "pulling images (nothing has changed yet)"
for image in "$MONGO7" "$MONGO8" "$REDIS" "$BRIDGE" "$TARGET"; do
  podman image exists "$image" || podman pull -q "$image" >/dev/null
done

need=$(du -sk "$ROOT" | cut -f1)
free=$(df -Pk "$ROOT" | awk 'NR==2 {print $4}')
[ "$free" -gt $((need * 2 + 5 * 1024 * 1024)) ] || die "not enough free space: ${free} KiB free, data is ${need} KiB"
say "copying $ROOT (${need} KiB) to $backup"
rm -rf "$backup"
cp -a --reflink=auto "$ROOT" "$backup"
touch "$backup/.complete"
sync -f "$backup"
touch "$state"

mongosh() { podman exec "$mongo" mongosh --quiet --eval "$1"; }
start_mongo() {
  podman rm -f "$mongo" >/dev/null 2>&1 || true
  podman run -d --name "$mongo" --network "$NET" --network-alias mongo \
    -v "$ROOT/mongo:/data/db" "$1" --replSet overleaf >/dev/null
  for _ in $(seq 1 90); do
    if mongosh 'if (!db.hello().isWritablePrimary) quit(1)' >/dev/null 2>&1; then
      say "MongoDB $(mongosh 'db.version()') is up"
      return
    fi
    sleep 2
  done
  die "MongoDB ($1) did not become primary"
}
set_fcv() {
  mongosh "const r = db.adminCommand({setFeatureCompatibilityVersion: '$1', confirm: true}); if (!r.ok) quit(1)" >/dev/null
  mongosh "if (db.adminCommand({getParameter: 1, featureCompatibilityVersion: 1}).featureCompatibilityVersion.version !== '$1') quit(1)"
  say "feature compatibility version is $1"
}
counts() {
  mongosh 'const d = db.getSiblingDB("sharelatex"); print(["users","projects","docs","deletedProjects"].map(c => c + "=" + d[c].countDocuments({})).join(" "))'
}
start_web() { # image, migration level
  podman rm -f "$web" >/dev/null 2>&1 || true
  podman run -d --name "$web" --network "$NET" -v "$ROOT/data:/var/lib/overleaf" \
    -e OVERLEAF_MONGO_URL='mongodb://mongo/sharelatex?replicaSet=overleaf' \
    -e OVERLEAF_REDIS_HOST=redis -e REDIS_HOST=redis \
    -e OVERLEAF_FILESTORE_MIGRATION_LEVEL="$2" "$1" >/dev/null
  for _ in $(seq 1 150); do
    if podman exec "$web" curl -fsS -m 5 -o /dev/null http://127.0.0.1/login 2>/dev/null; then
      say "Overleaf 5.5 is up (file migration level $2)"
      return
    fi
    [ -n "$(podman ps -q --filter "name=^$web\$")" ] || die "Overleaf stopped during startup"
    sleep 2
  done
  die "Overleaf did not answer within 5 minutes"
}
stop_web() { podman stop -t 90 "$web" >/dev/null; }
history() {
  podman exec "$web" /bin/bash -c "source /etc/overleaf/env.sh && source /etc/container_environment.sh && cd /overleaf/services/history-v1 && /sbin/setuser www-data node storage/scripts/back_fill_file_hash.mjs $1"
}

podman run -d --name "$redis" --network "$NET" --network-alias redis -v "$ROOT/redis:/data" "$REDIS" >/dev/null
start_mongo "$MONGO7"
set_fcv 7.0
before=$(counts)
say "before: $before"

start_web "$BRIDGE" 0
flushed=
for _ in $(seq 1 10); do
  out=$(podman exec "$web" /overleaf/bin/flush-history-queues 2>&1) || die "flushing the history failed: $out"
  if grep -q '"failedProjects":[1-9]' <<<"$out"; then die "projects failed to flush: $out"; fi
  if grep -q '"project_ids":0' <<<"$out"; then flushed=1; break; fi
  sleep 3
done
[ -n "$flushed" ] || die "history queues never emptied: $out"
say "history queues are empty"
stop_web

start_web "$BRIDGE" 1
history --all || die "the binary file migration reported failures"
history --report
stop_web

if [ -d "$ROOT/data/data/user_files" ]; then
  mv -T "$ROOT/data/data/user_files" "$ROOT/data/data/old_user_files"
fi
start_web "$BRIDGE" 2
stop_web

podman stop -t 60 "$mongo" >/dev/null
start_mongo "$MONGO8"
set_fcv 8.0
after=$(counts)
say "after: $after"
[ "$before" = "$after" ] || die "document counts changed"

stop_all
touch "$marker"
rm -f "$state"
say "done; the 5.5 data stays in $backup until you delete it"
