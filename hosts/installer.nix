# A NixOS installer USB that the desktop can reach right away: root over SSH
# with the desktop's key (keys/desktop.pub), on the LAN. Boot it on a new
# machine and the install runs from the desktop with nixos-anywhere
# (docs/hub.md). Build: nix build .#installer-iso
{
  lib,
  pkgs,
  modulesPath,
  ...
}:
{
  imports = [ "${modulesPath}/installer/cd-dvd/installation-cd-minimal.nix" ];
  networking.hostName = "hub-installer";
  services.openssh = {
    enable = true;
    settings.PermitRootLogin = lib.mkForce "prohibit-password";
  };
  users.users.root.openssh.authorizedKeys.keyFiles = [ ../keys/desktop.pub ];
  services.getty.helpLine = lib.mkForce ''

    hub installer: the desktop reaches this machine as root@\4 with its SSH key.
  '';
  # Enough to see what the machine is before deciding its layout.
  environment.systemPackages = with pkgs; [
    ethtool
    lshw
    pciutils
    smartmontools
  ];
  nix.settings.experimental-features = [
    "nix-command"
    "flakes"
  ];
  isoImage.squashfsCompression = "zstd -Xcompression-level 6";
}
