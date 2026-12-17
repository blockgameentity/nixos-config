# Bulk: the growable HDD pool (docs/storage-plan.md). One Btrfs filesystem on
# LUKS2 that starts as the 1 TB HDD and grows by adding drives to it
# (scripts/pool-add-drive.sh, then a line in extraDevices): every subvolume on
# it gets the new space, nothing moves and no path changes.
#   @bulk     replaceable data, shown at /srv/bulk through mergerfs so Google AI
#             Ultra (rclone crypt) can join later as a second branch
#   @zipline  Zipline's uploads (desu.hosting.ziplineRoot), via `mounts`
# One copy of everything: with several drives, losing one loses the files that
# had data on it, until the pool is converted to RAID1 (see the script).
#
# `branches`: whole disks that keep their own filesystem (and the files already
# on them) and join /srv/bulk as more mergerfs branches. Each mounts at
# /mnt/bulk/<name>. A disk that dies takes only its own files with it.
#
# `share`: /srv/bulk over NFSv4 to the tailnet addresses listed, mounted at
# the same path on the workstations (modules/bulk-client.nix).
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
  branchMounts = lib.mapAttrsToList (name: _: "/mnt/bulk/${name}") cfg.branches;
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
    branches = lib.mkOption {
      type = lib.types.attrsOf (lib.types.strMatching "/dev/disk/by-(uuid|id)/[^/]+");
      default = { };
      example = { cold = "/dev/disk/by-uuid/..."; };
      description = ''
        Disks with their own Btrfs filesystem that join /srv/bulk as they are
        (name -> device). Mounted read-write at /mnt/bulk/<name>; never formatted.
      '';
    };
    noCreateBranches = lib.mkOption {
      type = lib.types.listOf lib.types.path;
      default = [ ];
      description = "More branches that only hold what is moved there (=NC): the cloud drives (modules/bulk-cloud.nix).";
    };
    share = {
      clients = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "Tailnet addresses that may mount /srv/bulk over NFSv4.";
      };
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
      ${hddMount} = subvolumeMount "@bulk" // {
        options = [
          "subvol=@bulk"
          "relatime"
          "compress=zstd:3"
          "nofail"
        ];
      };
    }
    // lib.mapAttrs' (
      name: device:
      lib.nameValuePair "/mnt/bulk/${name}" {
        inherit device;
        fsType = "btrfs";
        options = [
          # Read times, at most daily: what the cloud tier calls least
          # recently used.
          "relatime"
          "compress=zstd:3"
          "nofail"
        ];
      }
    ) cfg.branches
    // {
      # mspmfs: a new file goes to a disk that already has its folder (a
      # folder's files stay together), the one with the most free space; when
      # no local disk has it (a folder moved to the cloud), to the one with the
      # longest part of its path. A new top-level folder goes to the emptiest.
      # The cloud branches (=NC) never get new files. Every branch must be
      # mounted first: an unmounted one would be an empty directory on the
      # system disk, and files would land there.
      "/srv/bulk" = {
        device = lib.concatStringsSep ":" (
          [ hddMount ] ++ branchMounts ++ map (b: "${b}=NC") cfg.noCreateBranches
        );
        fsType = "fuse.mergerfs";
        options = [
          "category.create=mspmfs"
          "minfreespace=50G"
          "moveonenospc=true"
          "fsname=bulk"
          "allow_other"
          "nofail"
          # Keep NFS handles alive. A path hash changes on every temporary
          # file rename. Hash branch + inode for files, path for merged dirs.
          "noforget"
          "inodecalc=hybrid-hash"
        ]
        ++ map (m: "x-systemd.requires-mounts-for=${m}") ([ hddMount ] ++ branchMounts);
      };
    };
    system.fsPackages = [ pkgs.mergerfs ];

    # /srv/bulk over NFSv4, to the listed tailnet addresses only. Not without
    # the pool: an unmounted /srv/bulk would export the system disk's empty
    # directory.
    services.nfs.server = lib.mkIf (cfg.share.clients != [ ]) {
      enable = true;
      exports = ''
        /srv/bulk ${
          lib.concatMapStringsSep " " (
            c: "${c}(rw,sync,no_subtree_check,fsid=1,root_squash)"
          ) cfg.share.clients
        }
      '';
    };
    services.nfs.settings.nfsd.vers3 = lib.mkIf (cfg.share.clients != [ ]) false;
    systemd.services.nfs-server.unitConfig.RequiresMountsFor = lib.mkIf (cfg.share.clients != [ ]) [
      "/srv/bulk"
    ];
    networking.firewall.interfaces.tailscale0.allowedTCPPorts = lib.mkIf (cfg.share.clients != [ ]) [ 2049 ];
    environment.systemPackages = [ pkgs.mergerfs ];
    # Scrub (modules/btrfs.nix) already covers every Btrfs filesystem in
    # fileSystems; the HDD gets no fstrim, which is harmless.
  };
}
