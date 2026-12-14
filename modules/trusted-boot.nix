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
# Staged half: `sudo trusted-boot`, run once per step; it works out where the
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
  device = config.boot.initrd.luks.devices.cryptroot.device;
  trusted-boot = pkgs.writeShellApplication {
    name = "trusted-boot";
    runtimeInputs = [ pkgs.sbctl pkgs.jq pkgs.cryptsetup config.systemd.package ];
    text = ''
      if [ "$(id -u)" != 0 ]; then echo "run it with sudo" >&2; exit 1; fi
      if [ ! -d /var/lib/sbctl/keys ]; then
        echo "No Secure Boot keys yet: switch to the configuration first (the bootloader install makes them)." >&2
        exit 1
      fi
      st=$(sbctl status --json)
      setup=$(jq -r .setup_mode <<<"$st")
      sb=$(jq -r .secure_boot <<<"$st")
      if [ "$sb" != true ]; then
        if [ "$setup" = true ]; then
          echo "Setup Mode: enrolling our keys with Microsoft's and the firmware's built-in ones."
          sbctl enroll-keys --microsoft --firmware-builtin
          sbctl verify || true
          echo
          echo "Done. Reboot into the firmware and turn Secure Boot on, then run 'sudo trusted-boot' again."
        else
          echo "Secure Boot is off and the firmware is not in Setup Mode."
          echo "Reboot into the firmware (systemctl reboot --firmware-setup), reset Secure Boot"
          echo "to Setup Mode (clear/delete the platform keys), boot NixOS and run this again."
        fi
        exit 0
      fi
      echo "Secure Boot is on."
      if systemd-cryptenroll ${device} 2>/dev/null | grep -q tpm2; then
        echo "The disk key is already sealed to the TPM. To redo it:"
        echo "  sudo systemd-cryptenroll --wipe-slot=tpm2 ${device}; sudo trusted-boot"
        exit 0
      fi
      echo "Sealing the disk key to the TPM (PCR 7${lib.optionalString cfg.tpmPin ", with a PIN"}). It asks for the current passphrase."
      systemd-cryptenroll --tpm2-device=auto --tpm2-pcrs=7 ${lib.optionalString cfg.tpmPin "--tpm2-with-pin=yes"} ${device}
      echo "Done: next boot unlocks ${if cfg.tpmPin then "with the PIN" else "on its own"}. The passphrase still works."
    '';
  };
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
    environment.systemPackages = [ pkgs.sbctl trusted-boot ];
  };
}
