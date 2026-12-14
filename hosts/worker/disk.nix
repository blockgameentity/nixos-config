# The worker's system disk (disko: nixos-anywhere partitions it at install).
# UEFI + Btrfs, one subvolume per purpose like desu (hosts/desu/
# hardware-configuration.nix). The tiny BIOS boot partition is unused on
# UEFI, and there in case the old board only boots in legacy mode.
#
# `device` is the system disk's /dev/disk/by-id path, set at install from
# what the installer sees (docs/hub.md). The spare disks are not here: they
# get their own layout once it is known what they hold.
{
  disko.devices.disk.system = {
    type = "disk";
    device = "/dev/disk/by-id/SET-AT-INSTALL";
    content = {
      type = "gpt";
      partitions = {
        bios = {
          size = "1M";
          type = "EF02";
        };
        ESP = {
          size = "1G";
          type = "EF00";
          content = {
            type = "filesystem";
            format = "vfat";
            mountpoint = "/boot";
            mountOptions = [ "umask=0077" ];
          };
        };
        root = {
          size = "100%";
          content = {
            type = "btrfs";
            extraArgs = [
              "-f"
              "-L"
              "nixos"
            ];
            subvolumes =
              let
                at = mountpoint: {
                  inherit mountpoint;
                  mountOptions = [
                    "noatime"
                    "compress=zstd:1"
                  ];
                };
              in
              {
                "@" = at "/";
                "@nix" = at "/nix";
                "@home" = at "/home";
                "@log" = at "/var/log";
                "@tmp" = at "/var/tmp";
                # Containers (podman, for queue jobs that build in one): no
                # compression, like desu's @docker.
                "@containers" = {
                  mountpoint = "/var/lib/containers";
                  mountOptions = [ "noatime" ];
                };
              };
          };
        };
      };
    };
  };
}
