# WSL host: there is no hardware to describe. WSL2 supplies the kernel, the
# boot path and the root filesystem (an ext4 VHDX that Windows manages), and
# NixOS-WSL (imported in configuration.nix) turns off the bootloader, initrd and
# kernel accordingly. The file exists only so mkHost treats every host the same
# way; do not run nixos-generate-config here, its output would describe the
# WSL utility VM, not a machine.
_: { }
