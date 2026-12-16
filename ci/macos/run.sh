#!/bin/sh
# One CI job in a macOS clone, as root, from the job disk that guest/job.sh unpacked
# into $1: address (10.203.N), jit (the runner's JIT config) and runner.tar.gz. The
# clone powers off when this returns (docs/macos-ci.md).
set -u
J=$1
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
