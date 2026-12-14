# Bulk: the growable HDD pool (docs/storage-plan.md). One Btrfs filesystem on
# LUKS2 that starts as the 1 TB HDD and grows by adding drives to it
# (scripts/pool-add-drive.sh, then a line in extraDevices): every subvolume on
# it gets the new space, nothing moves and no path changes.
#   @bulk     replaceable data, shown at /srv/bulk through mergerfs so Google AI
#             Ultra (rclone crypt) can join later as a second branch
#   @zipline  Zipline's uploads (desu.hosting.ziplineRoot), via `mounts`
# One copy of everything: with several drives, losing one loses the files that
# had data on it, until the pool is converted to RAID1 (see the script).
# scripts/bulk-setup.sh created the disk; this module only unlocks and mounts,
# and never formats anything.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.desu.bulk;
  hddMount = "/mnt/bulk/hdd";
  # The first member keeps the name it was created with; later ones count up.
  mapperName = i: if i == 0 then "bulk-hdd" else "bulk-${toString (i + 1)}";
  subvolumeMount = subvol: {
    device = "/dev/mapper/bulk-hdd";
    fsType = "btrfs";
    options = [
      "subvol=${subvol}"
      "noatime"
      "compress=zstd:3"
      "nofail"
    ];
  };
in
{
  options.desu.bulk = {
    enable = lib.mkEnableOption "the Bulk storage area at /srv/bulk";
    hddDevice = lib.mkOption {
      type = lib.types.strMatching "/dev/disk/by-id/[^/]+";
      description = "The LUKS2 partition on the Bulk HDD, by stable ID.";
    };
    extraDevices = lib.mkOption {
      type = lib.types.listOf (lib.types.strMatching "/dev/disk/by-id/[^/]+");
      default = [ ];
      description = ''
        LUKS2 partitions added to the pool later with scripts/pool-add-drive.sh,
        by stable ID, in the order they were added. They use the same key file.
      '';
    };
    mounts = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      example = { "/srv/zipline" = "@zipline"; };
      description = "Extra subvolumes of the pool to mount: mount point -> subvolume.";
    };
    hddKeyFile = lib.mkOption {
      type = lib.types.strMatching "/var/lib/secrets/[^/]+";
      default = "/var/lib/secrets/bulk-hdd.key";
      description = "Root-only key file that unlocks the HDD.";
    };
    owner = lib.mkOption {
      type = lib.types.str;
      default = "desu";
      description = "Who owns the top of /srv/bulk.";
    };
  };

  config = lib.mkIf cfg.enable {
    # Unlocked after boot, not in the initrd. nofail: a dead or missing HDD
    # leaves /srv/bulk unmounted instead of stopping the server from booting.
    # A multi-device Btrfs only becomes mountable once every member is unlocked:
    # systemd's btrfs udev rule holds the device unit back until then.
    environment.etc.crypttab.text = lib.concatStrings (
      lib.imap0 (
        i: device: "${mapperName i} ${device} ${cfg.hddKeyFile} luks,nofail\n"
      ) ([ cfg.hddDevice ] ++ cfg.extraDevices)
    );
    fileSystems = lib.mapAttrs (_: subvolumeMount) cfg.mounts // {
      ${hddMount} = subvolumeMount "@bulk";
      # ff with minfreespace: new files land on the first branch until it is
      # nearly full, then on the next one (Ultra, once it is added).
      "/srv/bulk" = {
        device = hddMount;
        fsType = "fuse.mergerfs";
        options = [
          "category.create=ff"
          "minfreespace=50G"
          "moveonenospc=true"
          "fsname=bulk"
          "allow_other"
          "nofail"
          "x-systemd.requires-mounts-for=${hddMount}"
        ];
      };
    };
    system.fsPackages = [ pkgs.mergerfs ];
    environment.systemPackages = [ pkgs.mergerfs ];
    # Scrub (modules/btrfs.nix) already covers every Btrfs filesystem in
    # fileSystems; the HDD gets no fstrim, which is harmless.
  };
}
