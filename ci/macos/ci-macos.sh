# ci-macos: builds and maintains the golden macOS image that macOS CI pools clone
# (docs/macos-ci.md). Run as root on desu. The golden VM runs on user networking with
# its SSH on 127.0.0.1:2290, its screen on QMP (screenshots, keys, clicks) and VNC on
# 127.0.0.1:5955; nothing of it is reachable from outside desu.
#
#   ci-macos vm [--picker] [INSTALLER.img]  boot the golden VM (foreground)
#   ci-macos ctl shot|key K..|type TEXT|click X Y|raw JSON
#   ci-macos serve                          serve the guest files to the VM (10.0.2.2:8090)
#   ci-macos ssh [COMMAND]                  SSH into the golden VM as runner
#   ci-macos publish                        publish the shut-down golden image to the pools
set -euo pipefail

ROOT=${CI_MACOS_ROOT:-/var/lib/ci-macos}
G=$ROOT/golden
QMP=/run/ci-macos-golden.qmp
KEY=$ROOT/ssh/id_ed25519

qmp() {
  printf '{"execute":"qmp_capabilities"}\n%s\n' "$1" | socat -t2 - "UNIX-CONNECT:$QMP" | tail -n +2
}
key() {
  local ks=""
  for k in "$@"; do ks="$ks{\"type\":\"qcode\",\"data\":\"$k\"},"; done
  qmp "{\"execute\":\"send-key\",\"arguments\":{\"keys\":[${ks%,}]}}" >/dev/null
  sleep 0.05
}
type_text() {
  local s=$1 c i
  for ((i = 0; i < ${#s}; i++)); do
    c=${s:i:1}
    case "$c" in
      [a-z0-9]) key "$c" ;;
      [A-Z]) key shift "${c,,}" ;;
      ' ') key spc ;; '/') key slash ;; '.') key dot ;; '-') key minus ;; '=') key equal ;;
      ';') key semicolon ;; ',') key comma ;; "'") key apostrophe ;; \\) key backslash ;;
      '[') key bracket_left ;; ']') key bracket_right ;; '`') key grave_accent ;;
      '_') key shift minus ;; ':') key shift semicolon ;; '"') key shift apostrophe ;;
      '|') key shift backslash ;; '>') key shift dot ;; '<') key shift comma ;;
      '&') key shift 7 ;; '$') key shift 4 ;; '*') key shift 8 ;; '(') key shift 9 ;;
      ')') key shift 0 ;; '~') key shift grave_accent ;; '@') key shift 2 ;; '#') key shift 3 ;;
      '+') key shift equal ;; '!') key shift 1 ;; '%') key shift 5 ;; '^') key shift 6 ;;
      '{') key shift bracket_left ;; '}') key shift bracket_right ;; '?') key shift slash ;;
      *) echo "cannot type '$c'" >&2; exit 1 ;;
    esac
  done
}

case "${1:-}" in
  vm)
    shift
    opencore=$G/OpenCore.qcow2
    if [ "${1:-}" = --picker ]; then opencore=$G/picker/OpenCore.qcow2; shift; fi
    cd "$G"
    [ -f disk.qcow2 ] || qemu-img create -q -f qcow2 disk.qcow2 128G
    [ -f vars.fd ] || cp OVMF_VARS.fd vars.fd
    installer=()
    if [ -n "${1:-}" ]; then
      # shellcheck disable=SC2054 # the commas are QEMU option syntax
      installer=(-drive "id=installer,if=none,format=raw,snapshot=on,file=$1"
                 -device ide-hd,bus=sata.4,drive=installer)
    fi
    rm -f "$QMP"
    # The devices of reims-vgpu's reims-ctl for an x86-64 VM on vmware-svga, and the
    # pools' (ci/controller.py, macos_command), plus input and a screen to drive it.
    exec qemu-system-x86_64 -name macos-golden \
      -machine q35,sata=off -accel kvm -m 8192 \
      -cpu Skylake-Client-noTSX-IBRS,kvm=on,vendor=GenuineIntel,+invtsc,vmware-cpuid-freq=on,+ssse3,+sse4.2,+popcnt,+avx,+aes,+xsave,+xsaveopt,check \
      -smp 8,sockets=1,cores=8,threads=1 \
      -global ICH9-LPC.acpi-pci-hotplug-with-bridge-support=off -global ICH9-LPC.disable_s3=1 \
      -device pcie-root-port,bus=pcie.0,addr=0x1,slot=1 \
      -device 'isa-applesmc,osk=ourhardworkbythesewordsguardedpleasedontsteal(c)AppleComputerInc' \
      -drive if=pflash,format=raw,readonly=on,file=OVMF_CODE.fd \
      -drive if=pflash,format=raw,file=vars.fd \
      -smbios type=2 \
      -device ich9-ahci,id=sata,addr=0x2 \
      -drive "id=opencore,if=none,format=qcow2,file=$opencore" \
      -device ide-hd,bus=sata.2,drive=opencore,bootindex=1 \
      -drive id=disk,if=none,format=qcow2,file=disk.qcow2,discard=unmap \
      -device nvme,drive=disk,serial=desu-ci,addr=0xa \
      "${installer[@]}" \
      -netdev user,id=net0,hostfwd=tcp:127.0.0.1:2290-:22 \
      -device virtio-net-pci,netdev=net0,addr=0x3 \
      -vga none -device vmware-svga,addr=0x4 \
      -device qemu-xhci,id=xhci,addr=0x5,p2=7,p3=7 \
      -device usb-kbd,bus=xhci.0 -device usb-tablet,bus=xhci.0 \
      -display none -vnc 127.0.0.1:55 \
      -qmp "unix:$QMP,server=on,wait=off" \
      -serial none -monitor none
    ;;
  ctl)
    shift
    case "${1:-}" in
      shot)
        qmp "{\"execute\":\"screendump\",\"arguments\":{\"filename\":\"$ROOT/shot.png\",\"format\":\"png\"}}" >/dev/null
        echo "$ROOT/shot.png" ;;
      key) shift; key "$@" ;;
      type) type_text "$2" ;;
      click)
        # Pixels of the guest's 1280x800 screen, on the absolute USB tablet.
        x=$(($2 * 32767 / ${W:-1280})) y=$(($3 * 32767 / ${H:-800}))
        qmp "{\"execute\":\"input-send-event\",\"arguments\":{\"events\":[{\"type\":\"abs\",\"data\":{\"axis\":\"x\",\"value\":$x}},{\"type\":\"abs\",\"data\":{\"axis\":\"y\",\"value\":$y}}]}}" >/dev/null
        sleep 0.2
        for down in true false; do
          qmp "{\"execute\":\"input-send-event\",\"arguments\":{\"events\":[{\"type\":\"btn\",\"data\":{\"down\":$down,\"button\":\"left\"}}]}}" >/dev/null
          sleep 0.1
        done ;;
      raw) qmp "$2" ;;
      *) echo "ci-macos ctl shot|key K..|type TEXT|click X Y|raw JSON" >&2; exit 2 ;;
    esac ;;
  serve)
    # The guest files and the golden VM's SSH key, on the loopback address the VM's
    # user networking reaches as 10.0.2.2.
    mkdir -p "$ROOT/ssh"
    [ -f "$KEY" ] || ssh-keygen -q -t ed25519 -N "" -C ci-macos-golden -f "$KEY"
    dir=$(mktemp -d)
    trap 'rm -rf "$dir"' EXIT
    cp @guest@/* "$dir/"
    cp "$KEY.pub" "$dir/authorized_keys"
    @busybox@ httpd -f -p 127.0.0.1:8090 -h "$dir" ;;
  ssh)
    shift
    exec ssh -i "$KEY" -p 2290 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
      -o LogLevel=ERROR runner@127.0.0.1 "$@" ;;
  publish)
    # The golden VM must be shut down, so its disk is consistent and nothing writes it.
    if [ -S "$QMP" ] && qmp '{"execute":"query-status"}' >/dev/null 2>&1; then
      echo "The golden VM is running; shut it down first (ci-macos ssh sudo shutdown -h now)" >&2
      exit 1
    fi
    new=$ROOT/image.new
    rm -rf "$new"
    mkdir -p "$new"
    qemu-img convert -p -O qcow2 "$G/disk.qcow2" "$new/disk.qcow2"
    cp "$G/vars.fd" "$G/OpenCore.qcow2" "$G/OVMF_CODE.fd" "$new/"
    chmod 0444 "$new"/*
    chmod 0755 "$new"
    sync
    # Jobs that are running keep the old image open; new jobs take the new one.
    if [ -d "$ROOT/image" ]; then mv "$ROOT/image" "$ROOT/image.old"; fi
    mv "$new" "$ROOT/image"
    rm -rf "$ROOT/image.old"
    ls -la "$ROOT/image" ;;
  *)
    sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//' >&2
    exit 2 ;;
esac
