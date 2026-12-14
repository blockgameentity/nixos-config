# Secure Boot (Limine signed with our own keys, plus Microsoft's so Windows,
# the NVIDIA option ROM and firmware drivers still load) and TPM2 unlock of the
# LUKS root, for the workstations.
#
# Declarative half (this module): sbctl keys are generated in /var/lib/sbctl on
# the first bootloader install, Limine is signed and its config (with every
# kernel's BLAKE2 hash and the command line) is enrolled into the signed binary,
# so the kernels need no signature of their own and nothing can be edited at
# boot. The initrd tries the TPM before asking for the passphrase.
#
# Staged half: `hub trusted-boot` (github.com/blockgameentity/hub; it asks for
# sudo itself), run once per step; it works out where the
# machine is:
#   1. keys exist but are not in the firmware -> reboot into the firmware,
#      reset Secure Boot to Setup Mode (delete/clear the keys), boot NixOS,
#      run it again: it enrolls ours + Microsoft's + the firmware's built-in;
#   2. enrolled -> reboot into the firmware and turn Secure Boot on;
#   3. Secure Boot on -> it seals the disk key to the TPM (PCR 7: the Secure
#      Boot state and keys), with a PIN where tpmPin is set. The passphrase
#      slot stays, as the fallback.
# Limine's own auto-enrolment is not used: it only runs at the moment keys are
# first generated, and fails silently outside Setup Mode.
{ config, lib, pkgs, ... }:
let
  cfg = config.desu.trustedBoot;
in {
  options.desu.trustedBoot = {
    enable = lib.mkEnableOption "Secure Boot (Limine + sbctl) and TPM2 unlock of cryptroot";
    tpmPin = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Ask for a PIN with the TPM. For a machine that can be stolen: without
        one, a thief's boot unlocks the disk by itself and only the lock
        screen stands in the way.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    boot.loader.limine.secureBoot = {
      enable = true;
      autoGenerateKeys = true;
    };
    # Tried first; the passphrase prompt follows if the TPM refuses.
    boot.initrd.luks.devices.cryptroot.crypttabExtraOpts = [ "tpm2-device=auto" ];
    boot.initrd.systemd.tpm2.enable = true;
    security.tpm2.enable = true;
    # `hub trusted-boot` (the staged half) calls sbctl and systemd-cryptenroll.
    environment.systemPackages = [ pkgs.sbctl ];
  };
}
