# Declarative mount/unlock integration for an already-created encrypted pool.
# This module NEVER partitions, formats, initialises LUKS or creates a filesystem.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.desu.storage;
  deviceType = lib.types.submodule {
    options = {
      name = lib.mkOption {
        type = lib.types.strMatching "[a-z][a-z0-9-]{0,31}";
        description = "Unique cryptsetup mapper name for this existing LUKS2 member.";
      };
      device = lib.mkOption {
        type = lib.types.strMatching "/dev/disk/by-id/[^/]+";
        description = "Stable whole-partition identifier. Never use /dev/sdX or /dev/nvmeXnY.";
      };
      keyFile = lib.mkOption {
        type = lib.types.nullOr (lib.types.strMatching "/var/lib/secrets/[^/]+");
        default = null;
        description = "Optional root-only runtime key file. Null requests an interactive LUKS passphrase.";
      };
      allowDiscards = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Pass TRIM through LUKS for SSD members; reveals allocated/free block patterns.";
      };
    };
  };
  mapperPaths = map (member: "/dev/mapper/${member.name}") cfg.devices;
  escapedMount = lib.replaceStrings [ "/" "-" ] [ "\\x2d" "\\x2d" ] (
    lib.removePrefix "/" cfg.mountPoint
  );
  mountUnit = "${escapedMount}.mount";
in
{
  options.desu.storage = {
    enable = lib.mkEnableOption "mounting an existing encrypted Btrfs RAID1 data pool";
    devices = lib.mkOption {
      type = lib.types.listOf deviceType;
      default = [ ];
      example = lib.literalExpression ''
        [ { name = "pool-a"; device = "/dev/disk/by-id/ata-MODEL-SERIAL-part2"; } ]
      '';
      description = "Existing LUKS2 members. Empty is valid only while the module is disabled.";
    };
    mountPoint = lib.mkOption {
      type = lib.types.path;
      default = "/srv/storage";
    };
    subvolume = lib.mkOption {
      type = lib.types.str;
      default = "@data";
      description = "Existing top-level Btrfs subvolume to mount; this module does not create it.";
    };
    mountOptions = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "noatime"
        "compress=zstd:1"
      ];
    };
    serviceUnits = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [
        "oxicloud.service"
        "zipline.service"
      ];
      description = "Services that must not run or write fallback directories when the pool is absent.";
    };
  };

  config = lib.mkMerge [
    {
      assertions = [
        {
          assertion = cfg.enable -> builtins.length cfg.devices >= 2;
          message = "desu.storage requires at least two verified LUKS members; enable only after physical inventory and explicit migration approval.";
        }
        {
          assertion =
            cfg.enable
            -> lib.unique (map (member: member.name) cfg.devices) == map (member: member.name) cfg.devices;
          message = "desu.storage cryptsetup names must be unique.";
        }
      ];
      environment.systemPackages = [
        pkgs.btrfs-progs
        pkgs.cryptsetup
        pkgs.smartmontools
        pkgs.nvme-cli
      ];
    }
    (lib.mkIf cfg.enable {
      # All mappers must be registered before stage 2 mounts a multi-device
      # filesystem. No degraded= mount option is supplied: a missing member is
      # an explicit recovery event, not a silent read-write fallback.
      boot.initrd.systemd.services.btrfs-data-scan = {
        description = "Discover all unlocked Btrfs data-pool members";
        requiredBy = [ "initrd-fs.target" ];
        before = [ "initrd-fs.target" ];
        after = [ "cryptsetup.target" ];
        wants = [ "cryptsetup.target" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${pkgs.btrfs-progs}/bin/btrfs device scan";
        };
      };
      boot.initrd.luks.devices = lib.listToAttrs (
        map (member: {
          inherit (member) name;
          value = {
            inherit (member) device allowDiscards;
            keyFile = lib.mkIf (member.keyFile != null) member.keyFile;
          };
        }) cfg.devices
      );
      fileSystems.${cfg.mountPoint} = {
        device = lib.head mapperPaths;
        fsType = "btrfs";
        options = [ "subvol=${cfg.subvolume}" ] ++ cfg.mountOptions;
        neededForBoot = false;
      };
      services.btrfs.autoScrub = {
        enable = true;
        fileSystems = lib.mkAfter [ cfg.mountPoint ];
      };
      services.fstrim.enable = true;
      # requiresMountsFor is not a portable unitConfig key on the stable NFS
      # module. Explicit dependencies work for native and container services.
      systemd.services = lib.genAttrs cfg.serviceUnits (_: {
        requires = [ mountUnit ];
        after = [ mountUnit ];
      });
    })
  ];
}
