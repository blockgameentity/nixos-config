# The worker's system disk (disko: nixos-anywhere partitions it at install).
# UEFI + Btrfs, one subvolume per purpose like desu (hosts/desu/
# hardware-configuration.nix). The board (Acer Aspire XC-230) boots UEFI, so
# the tiny BIOS boot partition is unused; it costs 1 MiB.
#
# `device`: the Samsung 850 EVO 250 GB, by serial; it was desu's "vrchat"
# pool disk until 2026-12-14. The board has a second SATA port, free for a
# spare disk with its own layout later.
{
  disko.devices.disk.system = {
    type = "disk";
    device = "/dev/disk/by-id/ata-Samsung_SSD_850_EVO_250GB_S3R0NF0JB16960H";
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
