# Windows CI on desu

A `guest = "windows"` pool (`services.disposableRunners.pools.<name>`) gives each job its own
copy-on-write clone of one golden Windows Server 2025 image. The clone runs one GitHub JIT
runner, powers off and is deleted, behind the same network isolation as the Linux and macOS
guests. The image has Visual Studio 2022 Build Tools (x64 and ARM64 compilers, clang, the
Windows SDK), Git with bash, PowerShell 7, CMake, Python, Node.js and 7-Zip. It has no Rust:
workflows install their own toolchain. ARM64 programs can be built, not run.

```yaml
runs-on: [self-hosted, Windows, X64, ci-examwatcher-windows-x64]
```

## How a job runs

Desmonika makes the overlay and a job disk, as for macOS: a raw tar with the address, the
JIT config, the runner (`windows.runner`) and `ci/windows/run.ps1`. In the guest, the
startup task `desu-ci-job` (`ci/windows/job.ps1`) finds that disk, unpacks it, runs
`run.ps1` as `runner` (an administrator, as on GitHub's image) and powers off. There are no
snapshots, so a job starts after a full boot.

## Licence

The image is built from Microsoft's evaluation ISO, which stops working 180 days after the
image was built and is licensed for evaluation only. For lasting use, build from a licensed
ISO, or set a purchased key in the golden image (`slmgr /ipk`, after `dism /set-edition`
for an evaluation edition).

## Building the golden image

Unattended, on any machine with KVM, 8 GiB of free RAM and about 60 GB of disk:

```sh
nix shell nixpkgs#qemu_kvm nixpkgs#xorriso -c ci/windows/build.sh \
  server2025.iso "$(nix build --no-link --print-out-paths nixpkgs#virtio-win)" out
```

`out/build.log` follows the installation. Then publish it on desu, as root; the next
queued job boots from it:

```sh
install -d /var/lib/ci-windows/image
install -m 0644 disk.qcow2 /var/lib/ci-windows/image/disk.new
mv /var/lib/ci-windows/image/disk.new /var/lib/ci-windows/image/disk.qcow2
```
