# Bulk: replaceable data with a single copy (docs/storage-plan.md).
# Today it is the 1 TB HDD (LUKS2 + Btrfs), shown at /srv/bulk through mergerfs
# so Google AI Ultra (rclone crypt) can join later as a second branch without the
# path changing. scripts/bulk-setup.sh creates the disk; this module only unlocks
# and mounts it, and never formats anything.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.desu.bulk;
  hddMount = "/mnt/bulk/hdd";
in
{
  options.desu.bulk = {
    enable = lib.mkEnableOption "the Bulk storage area at /srv/bulk";
    hddDevice = lib.mkOption {
      type = lib.types.strMatching "/dev/disk/by-id/[^/]+";
      description = "The LUKS2 partition on the Bulk HDD, by stable ID.";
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
    environment.etc.crypttab.text = ''
      bulk-hdd ${cfg.hddDevice} ${cfg.hddKeyFile} luks,nofail
    '';
    fileSystems.${hddMount} = {
      device = "/dev/mapper/bulk-hdd";
      fsType = "btrfs";
      options = [
        "subvol=@bulk"
        "noatime"
        "compress=zstd:3"
        "nofail"
      ];
    };
    # ff with minfreespace: new files land on the first branch until it is
    # nearly full, then on the next one (Ultra, once it is added).
    fileSystems."/srv/bulk" = {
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
    system.fsPackages = [ pkgs.mergerfs ];
    environment.systemPackages = [ pkgs.mergerfs ];
    # Scrub (modules/btrfs.nix) already covers every Btrfs filesystem in
    # fileSystems; the HDD gets no fstrim, which is harmless.
  };
}
