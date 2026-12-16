#!/bin/sh
# This bootstrap is captured before a runner is registered. The separate SATA
# disk carries the one-time payload on resume. Raw reads bypass the old cache.
set -eu
J=$1
for d in /dev/rdisk[0-9] /dev/rdisk[0-9][0-9]; do
  [ -e "$d" ] || continue
  if [ "$(dd if="$d" bs=512 count=1 2>/dev/null | head -c 8)" = DESUWAIT ]; then
    signal() { printf '%-512s' "$1" | dd of="$d" bs=512 count=1 conv=notrunc 2>/dev/null; }
    signal READY
    until [ "$(dd if="$d" bs=512 skip=1 count=1 2>/dev/null | head -c 7)" = DESUJOB ]; do
      sleep .2
    done
    dd if="$d" bs=512 skip=2 count=128 2>/dev/null | tar -xf - -C "$J"
    cd "$J/desu-job"
    cat seed >/dev/random
    date -u "$(cat utc)"
    cp jit address "$J/"
    if [ "$(cat jit)" = DESU_PROBE ]; then
      xcrun --find clang
      printf 'int main(void){return 0;}\n' > probe.c
      xcrun clang -arch arm64 probe.c -o arm
      xcrun clang -arch x86_64 probe.c -o intel
      test -x intel
      lipo arm -verify_arch arm64
      ./intel
      signal ACK
      sleep 3
      exit 0
    fi
    rm -f seed jit
    signal ACK
    exec /bin/sh ./run.sh "$J"
  fi
done
exit 1
