#!/bin/sh
# One CI job in a macOS clone, as root, from the job disk that guest/job.sh unpacked
# into $1: address (10.203.N), jit (the runner's JIT config) and runner.tar.gz. The
# clone powers off when this returns (docs/macos-ci.md).
set -u
J=$1
# Heartbeats: every 15 s, the guest's memory, swap and disk go onto the job disk (the
# raw disk resume.sh signalled ACK on), in a ring of 8 blocks of 4 KiB from 512 KiB.
# The host's controller prints the newest when the guest ends (Desmonika src/vm.rs
# `report`), so a clone that dies mid-job says what it looked like just before.
heartbeat() {
  disk=""
  for d in /dev/rdisk[0-9] /dev/rdisk[0-9][0-9]; do
    [ -e "$d" ] || continue
    if [ "$(dd if="$d" bs=512 count=1 2>/dev/null | head -c 3)" = ACK ]; then disk=$d; break; fi
  done
  [ -n "$disk" ] || return 0
  beat=/private/var/run/desu-heartbeat
  n=0
  while :; do
    {
      echo "seq=$n $(date -u +%FT%TZ) $(uptime | sed 's/.*up/up/')"
      sysctl -n vm.swapusage
      memory_pressure -Q 2>/dev/null | tail -1
      vm_stat | grep -E 'free|compressor|Swapouts|Pageouts'
      df -h /System/Volumes/Data | tail -1
      ps -axm -o rss=,comm= | head -6 | awk '{n=split($2,a,"/"); printf "rss %d MiB %s\n", $1/1024, a[n]}'
    } 2>&1 | head -c 4000 >"$beat"
    dd if="$beat" of="$disk" bs=4096 seek=$((128 + n % 8)) count=1 conv=notrunc,sync 2>/dev/null
    n=$((n + 1))
    sleep 15
  done
}
heartbeat </dev/null >/dev/null 2>&1 &
heartbeat_pid=$!
trap 'kill "$heartbeat_pid" 2>/dev/null' EXIT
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
