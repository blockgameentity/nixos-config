# macOS CI on desu

desu runs x86-64 macOS (Tahoe 26.7.1) in QEMU/KVM for headless macOS builds. Each job
of a `guest = "macos"` pool (`services.disposableRunners.pools.<name>`) boots its own
copy-on-write clone of one golden macOS image, runs one GitHub JIT runner, powers off
and is deleted, like the Linux pools. It is compile-only: no GPU, so no GUI or Metal
tests. An x86-64 guest builds `aarch64-apple-darwin` too (Apple's SDK is universal),
but cannot run arm64 code.

The pieces come from [reims-vgpu](https://github.com/steelbrain/reims-vgpu)'s
tooling, without its GPU: `reims-util` (`nix run .#reims-util`) makes the OpenCore
image and downloads Apple's installer, and the QEMU devices are those `reims-ctl`
gives an x86-64 VM on `vmware-svga`. desu's own `qemu_kvm` runs it, on Linux 6.18;
reims-vgpu's kernel requirement is only for its GPU.

## How a job runs

`ci/controller.py` (`macos_command`, `macos_job_disk`):

1. A qcow2 overlay of `/var/lib/ci-macos/image/disk.qcow2` and a copy of its NVRAM
   (`vars.fd`, which names the startup disk).
2. A JIT runner registration, as for Linux.
3. The job disk: macOS has no `fw_cfg` driver, so the address, the JIT config and the
   runner (`macos.runner`, actions-runner osx-x64) go in a tar archive attached as a
   raw SATA disk of its own (deleted with the overlay), whose first member is `desu-ci-job/`.
4. QEMU with `-nodefaults`, the seccomp sandbox, no display, no monitor and the pool's
   tap, so the guest sits behind the same nftables isolation as the Linux guests.
5. In the guest, `/Library/DesuCI/job.sh` (a LaunchDaemon) finds that disk, sets the
   static address `10.203.N.2/30` and 1.1.1.1 as DNS, starts the runner as the
   `runner` user (passwordless sudo, as on GitHub's macOS images) and shuts down when
   it exits. QEMU exits with it; the controller deletes the overlay and registration.

The golden image is built once and only changes when it is rebuilt and published.

## Building the golden image

Everything runs as root on desu, with the `ci-macos` command (`ci/macos/ci-macos.sh`).
The golden VM uses user networking. Its SSH is forwarded to `127.0.0.1:2290` and its
screen is reached through QMP; nothing is reachable from outside desu.

```sh
# 1. OpenCore, OVMF and the offline installer (17 GiB), from Apple, checked by reims-util.
cd /var/lib/ci-macos/golden
reims-util opencore -o OpenCore.qcow2          # note the SMBIOS identity it prints
reims-util opencore -o picker/OpenCore.qcow2 --text-picker --show-picker --timeout 0 \
  --serial … --mlb … --uuid … --rom …         # same identity, with a boot picker
reims-util offline-installer 26.7.1 -o .

# 2. Install macOS. Drive the screen with `ci-macos ctl shot` (a PNG of the screen),
#    `ctl click X Y`, `ctl type TEXT` and `ctl key ret`.
systemd-run --unit=ci-macos-golden ci-macos vm macOS-Tahoe-26.7.1-25G241-offline-installer.img
#    Language → Utilities → Terminal, then:
#      diskutil eraseDisk APFS Macintosh\ HD GPT disk0 && sh /Volumes/Installer/install-macos.sh
#    The installer reboots a few times and stops at Setup Assistant.

# 3. Set the image up from Recovery: boot with the picker image, pick the installer's
#    Recovery, open Terminal and run the setup script.
systemctl stop ci-macos-golden
systemd-run --unit=ci-macos-serve ci-macos serve
systemd-run --unit=ci-macos-golden ci-macos vm --picker macOS-Tahoe-26.7.1-25G241-offline-installer.img
#      curl -fsS http://10.0.2.2:8090/setup.sh | sh
#    It makes the runner user (SSH key only), skips Setup Assistant and installs the
#    boot and job daemons (ci/macos/guest/).

# 4. Boot macOS and install the build tools over SSH.
systemctl stop ci-macos-golden ci-macos-serve
systemd-run --unit=ci-macos-golden ci-macos vm
ci-macos ssh 'sudo touch /tmp/.com.apple.dt.CommandLineTools.installondemand.in-progress;
  softwareupdate -l'                           # find "Command Line Tools for Xcode-…"
ci-macos ssh 'sudo softwareupdate -i "Command Line Tools for Xcode-…" --agree-to-license'
#    Full Xcode (required by xcodebuild, e.g. cidre): download Xcode_26.6_Universal.xip
#    (the last release supporting x86-64; Xcode 27+ is arm64-only), expand into
#    /Applications/Xcode.app, select it, accept the license, run -runFirstLaunch, and
#    sign out / wipe any Apple ID caches or keychains before shutting down.
ci-macos ssh 'sudo shutdown -h now'

# 5. Publish it to the pools (new VMs take the new image; restart idle pools so
#    already-booted idle VMs pick it up immediately).
ci-macos publish
systemctl restart ci-runner-lectica-macos ci-runner-examwatcher-macos
```

To update macOS or the tools later, boot the golden VM again (step 4), change it over
SSH, shut it down and publish. Pools never write the golden disk, so it can be
rebuilt while they run from the published copy.

## Using it from a workflow

```yaml
runs-on: [self-hosted, macOS, X64, ci-lectica-macos-x64]
```

The image has the Xcode Command Line Tools and full Xcode 26.6 Universal
(`/Applications/Xcode.app`, macOS 26.5 SDK, `xcodebuild`, `clang`, `swift`, `git`,
`lipo`), and no Rust or Homebrew: workflows install their own toolchain, as on the
Linux pools. Jobs start empty, with no cache between them.
