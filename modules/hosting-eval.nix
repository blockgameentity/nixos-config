# Evaluation-only synthetic hardware: no real device or service is enabled on a host.
{ ... }:
{
  imports = [ ./edge.nix ./storage.nix ./hosting.nix ];
  fileSystems."/" = {
    device = "/dev/test";
    fsType = "ext4";
  };
  boot.loader.grub.devices = [ "/dev/test" ];
  system.stateVersion = "26.05";
  desu.storage = {
    enable = true;
    devices = [
      { name = "test-a"; device = "/dev/disk/by-id/test-a"; }
      { name = "test-b"; device = "/dev/disk/by-id/test-b"; }
    ];
  };
  desu.hosting = {
    zipline = true;
    oxicloud = true;
    authentik = true;
    webdavTailscale = true;
    nfs = true;
    nfsClients = [ "desktop.example.ts.net" ];
  };
}
