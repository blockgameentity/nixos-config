# Memory/swap policy for every host in this repo.
#
# zswap (compressed swap cache in RAM) instead of zram. zswap keeps the swap
# device as the real backing store and compresses pages on the way out, so a
# larger working set fits in RAM while overflow still lands on disk. zram does
# the opposite: it invents a RAM-backed swap device and throws the disk away,
# which is why it is banned here.
#
# zswap is only useful with a swap device behind it - the NixOS module asserts
# that - so this module also creates one swap file on the root subvolume.
# Hibernation is deliberately not configured: a btrfs swap file cannot be a
# hibernation image target.
{ config, lib, ... }:
let
  cfg = config.desu.memory;
in {
  options.desu.memory = {
    swapFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = "/swap";
      description = ''
        Swap file created on the root subvolume (not /home, not a separate
        partition). On btrfs the module creates it with `btrfs filesystem
        mkswapfile`, which sets NOCOW and turns compression off for the file -
        a btrfs swap file cannot be compressed or CoW.

        Set to `null` on a host that provides its own swap device (the laptop
        uses a swap LV so it can hibernate: hibernation into a btrfs swap file
        needs `resume_offset`, a block device does not).
      '';
    };

    swapSizeMiB = lib.mkOption {
      type = lib.types.int;
      default = 8192;
      description = ''
        Swap file size in MiB, ignored when `swapFile` is `null`. Smaller than
        RAM on purpose: zswap stores compressed pages in RAM, so the file only
        holds the overflow. Raise it per host if a machine swaps hard (CI builds
        on the server, for example).
      '';
    };

    protectSession = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Workstation policy: nothing the user is working in is killed for
        memory. Under pressure the work slows down instead.

        - systemd-oomd is off. Ghostty puts every terminal in its own scope
          with `ManagedOOMMemoryPressure=kill`, so with oomd running, 30 s of
          heavy pressure (a cargo gate, a big link) kills that terminal and
          everything in it.
        - The login session (compositor, terminal emulator, bars, portals)
          keeps `sessionMemoryLow` resident. With swappiness 100 the kernel
          otherwise swaps the compositor and Ghostty out like anything else,
          and a GUI process waiting on swap-in stops reading its Wayland
          socket.
        - Nix builds are throttled at `MemoryHigh` rather than allowed to push
          the session out, and are the kernel OOM killer's first choice if
          RAM and swap are both exhausted: a failed build can be rerun.
        - Apps the user manager starts (its `app.slice`) are throttled at
          `appsMemoryHigh`. `memory.low` above only shields the session from
          reclaim; it cannot help when free pages run out, and the compositor's
          GPU buffer allocations then fail and it dies.
      '';
    };

    appsMemoryHigh = lib.mkOption {
      type = lib.types.str;
      default = "80%";
      description = ''
        cgroup memory.high on the user manager's `app.slice`, where everything
        launched from the launcher or a terminal runs (the compositor runs in
        the login session scope, outside it). Above this the apps are made to
        reclaim and swap their own memory, and allocating tasks are slowed to
        the rate reclaim keeps up with, so free memory for the session never
        runs dry. A percentage is of physical RAM.

        Why: a Unity asset import grew to 27 GiB resident plus 20 GiB swap
        faster than global reclaim could swap it out. Free memory hit zero,
        the NVIDIA driver could not allocate Wayfire's buffers, and Wayfire
        crashed (twice on 2026-12-11).
      '';
    };

    sessionMemoryLow = lib.mkOption {
      type = lib.types.str;
      default = "3G";
      description = ''
        Memory the login session keeps resident under pressure (cgroup
        memory.low on session-*.scope and on each parent slice). The desktop
        session sits around 1 GiB with Wayfire, Ghostty, Xwayland and the bars.
      '';
    };
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.protectSession {
      systemd.oomd.enable = false;

      # memory.low protects only as far as every ancestor protects too, so the
      # whole chain user.slice -> user-UID.slice -> session-N.scope carries it.
      # memory_recursiveprot (systemd's default cgroup2 mount option) hands a
      # parent's unclaimed protection on to its other children.
      systemd.units = lib.genAttrs ["user.slice" "user-.slice" "session-.scope"] (name: {
        overrideStrategy = "asDropin";
        text = ''
          [${
            if lib.hasSuffix ".scope" name
            then "Scope"
            else "Slice"
          }]
          MemoryLow=${cfg.sessionMemoryLow}
        '';
      });

      # The user manager's app.slice (user@UID.service/app.slice), not the
      # system one: a drop-in in /etc/systemd/user applies to every user.
      systemd.user.units."app.slice" = {
        overrideStrategy = "asDropin";
        text = ''
          [Slice]
          MemoryHigh=${cfg.appsMemoryHigh}
        '';
      };

      systemd.services.nix-daemon.serviceConfig = {
        MemoryHigh = "75%";
        OOMScoreAdjust = 500;
      };

      # Start freeing memory in the background at 1 % of RAM left (about 370 MB
      # on 32 GB) instead of 0.1 % (95 MB). At 0.1 % a burst of allocations
      # reached the 64 MB floor first, where every program has to free memory
      # itself before it can go on, and where drivers get none at all.
      boot.kernel.sysctl."vm.watermark_scale_factor" = 100;
    })
    {
      # Hard rule, not a default: a host that tries `zramSwap.enable = true`
      # fails evaluation instead of silently running two compressors on top of
      # each other.
      zramSwap.enable = false;

      boot.zswap = {
        enable = true;
        # zstd: best ratio, and the swap-out path is not latency critical here.
        compressor = "zstd";
        maxPoolPercent = 25;
        shrinkerEnabled = true;
      };

      swapDevices = lib.mkIf (cfg.swapFile != null) [
        {
          device = cfg.swapFile;
          size = cfg.swapSizeMiB;
        }
      ];

      boot.kernel.sysctl = {
        # With zswap, swapped pages are still in RAM (compressed), so pushing
        # anonymous pages out early is cheap. 100 also keeps page cache for I/O.
        "vm.swappiness" = 100;
        # zswap works on single pages; readahead clusters only add latency.
        "vm.page-cluster" = 0;
      };
    }
  ];
}
