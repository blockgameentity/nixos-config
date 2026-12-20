#!/bin/sh
# One CI job in a macOS clone, as root, from the job disk that guest/job.sh unpacked
# into $1: address (10.203.N), jit (the runner's JIT config) and runner.tar.gz. The
# clone powers off when this returns (docs/macos-ci.md).
set -u
J=$1
# Heartbeats: every 15 s, the guest's memory, swap and disk go onto a raw disk the host
# reads after the guest ends (Desmonika src/vm.rs `report`): the payload disk resume.sh
# signalled ACK on, or a cold boot's job disk, whose archive guest/job.sh has already
# unpacked. Eight 4 KiB blocks from 512 KiB are a ring; the ninth gets one last beat
# when the runner exits. A clone that dies mid-job then says what it looked like just
# before, and whether the runner exited first (and how) or the guest went down under it.
beat_disk() {
  for want in ACK desu-ci-job/; do
    for d in /dev/rdisk[0-9] /dev/rdisk[0-9][0-9]; do
      [ -e "$d" ] || continue
      if [ "$(dd if="$d" bs=512 count=1 2>/dev/null | head -c ${#want})" = "$want" ]; then
        echo "$d"; return 0
      fi
    done
  done
  return 1
}
beat() { # seq, block, extra lines
  {
    echo "seq=$1 $(date -u +%FT%TZ) $(uptime | sed 's/.*up/up/')"
    [ -z "${3:-}" ] || echo "$3"
    sysctl -n vm.swapusage
    memory_pressure -Q 2>/dev/null | tail -1
    vm_stat | grep -E 'free|compressor|Swapouts|Pageouts'
    df -h /System/Volumes/Data | tail -1
    ps -axm -o rss=,comm= | head -6 | awk '{n=split($2,a,"/"); printf "rss %d MiB %s\n", $1/1024, a[n]}'
  } 2>&1 | head -c 4000 >/private/var/run/desu-heartbeat
  dd if=/private/var/run/desu-heartbeat of="$beat_disk" bs=4096 seek=$((128 + $2)) count=1 conv=notrunc,sync 2>/dev/null
}
beat_disk=$(beat_disk) || beat_disk=""
heartbeat_pid=""
if [ -n "$beat_disk" ]; then
  (n=0; while :; do beat $n $((n % 8)); n=$((n + 1)); sleep 15; done) </dev/null >/dev/null 2>&1 &
  heartbeat_pid=$!
fi
trap '[ -z "$heartbeat_pid" ] || kill "$heartbeat_pid" 2>/dev/null' EXIT
address=$(cat "$J/address")
service=$(networksetup -listallnetworkservices | sed 1d | grep -v '^\*' | grep -viE 'wi-fi|bluetooth|thunderbolt' | head -1)
networksetup -setmanual "$service" "$address.2" 255.255.255.252 "$address.1"
networksetup -setdnsservers "$service" 1.1.1.1 1.0.0.1
networksetup -setv6off "$service" 2>/dev/null || true
R=/Users/runner/actions-runner
rm -rf "$R"
mkdir -p "$R"
tar -xzf "$J/runner.tar.gz" -C "$R"
chown -R runner:staff "$R"
# The JIT config goes to the runner user alone, which deletes it before the runner starts.
install -m 600 -o runner -g staff "$J/jit" /Users/runner/.jit
rm -f "$J/jit"
for _ in $(seq 60); do route -n get default >/dev/null 2>&1 && break; sleep 1; done
echo "desu-ci: starting the runner on $address.2 ($service)"
sudo -u runner -H /bin/sh -c 'cd /Users/runner/actions-runner && jit=$(cat /Users/runner/.jit) && rm -f /Users/runner/.jit && exec ./run.sh --jitconfig "$jit"'
status=$?
if [ -n "$beat_disk" ]; then
  kill "$heartbeat_pid" 2>/dev/null
  beat 999999 8 "runner exited $status; last runner log lines:
$(tail -n 6 "$(ls -t "$R"/_diag/Runner_*.log 2>/dev/null | head -1)" 2>/dev/null | cut -c1-200)"
fi
exit "$status"
