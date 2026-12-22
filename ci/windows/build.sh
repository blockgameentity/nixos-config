#!/usr/bin/env bash
# Builds the golden Windows image unattended (docs/windows-ci.md):
#   build.sh WINDOWS.iso VIRTIO_WIN_DIR OUTPUT_DIR
# Needs /dev/kvm, qemu and xorriso; takes about an hour. Writes OUTPUT_DIR/disk.qcow2
# and OUTPUT_DIR/build.log. Nothing listens outside this machine.
set -euo pipefail
iso=$(realpath "$1") virtio=$(realpath "$2") out=$(realpath -m "$3")
here=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$out"
[ ! -e "$out/disk.qcow2" ] || { echo "$out/disk.qcow2 exists" >&2; exit 1; }
work=$(mktemp -d "$out/work.XXXXXX")
trap 'rm -rf "$work"' EXIT
umask 077
mkdir -p "$work/cd/drivers"
for d in viostor NetKVM Balloon; do cp -r --no-preserve=mode "$virtio/$d/2k25/amd64" "$work/cd/drivers/$d"; done
password="Ci1-$(od -An -N18 -tx1 /dev/urandom | tr -d ' \n')"
sed "s/@PASSWORD@/$password/g" "$here/autounattend.xml" >"$work/cd/autounattend.xml"
cp "$here/setup.ps1" "$here/job.ps1" "$work/cd/"
xorriso -as mkisofs -quiet -J -r -V DESUCI -o "$work/config.iso" "$work/cd"
qemu-img create -q -f qcow2 "$work/disk.qcow2" 128G
: >"$out/build.log"
timeout 3h qemu-system-x86_64 -nodefaults -machine q35 -accel kvm \
  -cpu host,hv_relaxed,hv_vapic,hv_spinlocks=0x1fff,hv_time \
  -smp "${CPUS:-6},sockets=1" -m "${MEMORY:-8192}" -display none -vga std \
  -serial "file:$out/build.log" -monitor none -qmp "unix:$out/qmp.sock,server=on,wait=off" \
  -drive "id=disk,if=none,format=qcow2,discard=unmap,detect-zeroes=unmap,cache=unsafe,file=$work/disk.qcow2" \
  -device virtio-blk-pci,drive=disk,bootindex=1 \
  -drive "id=win,if=none,media=cdrom,readonly=on,file=$iso" -device ide-cd,bus=ide.0,drive=win,bootindex=2 \
  -drive "id=cfg,if=none,media=cdrom,readonly=on,file=$work/config.iso" -device ide-cd,bus=ide.1,drive=cfg \
  -netdev user,id=net0 -device virtio-net-pci,netdev=net0
rm -f "$out/qmp.sock"
grep -q '^desu-ci: OK' "$out/build.log" || { tail -5 "$out/build.log" >&2; exit 1; }
qemu-img convert -c -O qcow2 -o compression_type=zstd "$work/disk.qcow2" "$out/disk.qcow2"
ls -lh "$out/disk.qcow2"
