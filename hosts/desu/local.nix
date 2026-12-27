# Deployment-specific values. Never put secret VALUES in this file.
{ config, lib, pkgs, ... }: {
  desu.edge.proxies."ci.desu.re" = {
    port = 9276;
    extraConfig = ''
      @invalidHook not path /webhook
      respond @invalidHook 404
      request_body {
        max_size 2MB
      }
    '';
  };
  systemd.services.ci-webhook = {
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      DynamicUser = true;
      RuntimeDirectory = "ci-webhook";
      LoadCredential = "secret:/var/lib/secrets/ci-webhook";
      ExecStart = "${pkgs.desmonika}/bin/desmonika webhook";
      Restart = "always";
      RestartSec = 5;
      ProtectHome = true;
      ProtectSystem = "strict";
      PrivateTmp = true;
      NoNewPrivileges = true;
      RestrictAddressFamilies = [ "AF_INET" ];
      IPAddressDeny = "any";
      IPAddressAllow = "localhost";
      MemoryMax = "128M";
    };
  };
  services.disposableRunners = {
    # Room for the running guests; the golden images and the reseed node take most of the rest.
    minimumFreeGiB = 100;
    # These pools are trust = "private" (the default): the controller refuses jobs if a
    # repository is public or an organization group allows public repositories. A
    # public repository gets its own trust = "public" pool instead (ci/README.md).
    snapshots = true;
    queueCredentials = "/home/desu/.config/gh/hosts.yml";
    serveQueuePort = 9277;
    pools = {
      desu-renai = {
        extraSlots = 1;
        organization = "desu-renai";
        runnerGroup = "Default";
        tokenFile = "/var/lib/secrets/ci-desu-renai-token";
        # Guest zstd zramSwap (50%) gives ~9 GiB effective RAM in 6 GiB guest RAM,
        # letting 5 Linux VMs fit concurrently inside desu's 36 GiB budget.
        memoryMiB = 6144;
        # renai's jobs are cold builds (no cache survives a VM) of a large workspace on
        # 4 vCPUs, and its workflows allow up to 240 minutes; the default 1 h TTL would
        # retire a guest mid-job.
        ttlSeconds = 14400;
      };
      examwatcher = {
        # First in the queue, ahead of every other project (owner, 2026-12-22).
        priority = 0;
        extraSlots = 3;
        organization = "ExamWatcher";
        # Private repositories only; explicitly exclude any public repositories.
        runnerGroup = "Self-hosted CI";
        tokenFile = "/var/lib/secrets/ci-examwatcher-token";
        memoryMiB = 6144;
        # The desktop release build allows itself 180 minutes; the default 1 h would retire it mid-job.
        ttlSeconds = 14400;
      };
      cheesetool = {
        extraSlots = 3;
        repository = "blockgameentity/cheesetool";
        tokenFile = "/var/lib/secrets/ci-cheesetool-token";
        memoryMiB = 6144;
      };
      pawchive-downloader = {
        extraSlots = 2;
        repository = "blockgameentity/pawchive_downloader";
        tokenFile = "/var/lib/secrets/ci-pawchive-downloader-token";
        memoryMiB = 6144;
      };
      # Lectica is public: its own trust = "public" pools. Only its nightly workflow
      # (pushes to the `nightly` branch) targets them; a fresh VM per job, no caches.
      # Three base controllers and one burst slot share ci-lectica-x64.
      # Release builds (LTO, Android SDK from scratch) need over an hour.
    } // builtins.listToAttrs (map (name: {
      inherit name;
      value = {
        extraSlots = if name == "lectica-1" then 1 else 0;
        repository = "O-Blocken/lectica";
        trust = "public";
        tokenFile = "/var/lib/secrets/ci-lectica-token";
        labels = [ "self-hosted" "Linux" "X64" "ci-lectica-x64" ];
        memoryMiB = 6144;
        ttlSeconds = 7200;
      };
    }) [ "lectica-1" "lectica-2" "lectica-3" ]) // {
      # Lectica's macOS builds: one clone of the golden macOS image per job
      # (docs/macos-ci.md), label ci-lectica-macos-x64. Waits for the image.
      lectica-macos = {
        repository = "O-Blocken/lectica";
        trust = "public";
        tokenFile = "/var/lib/secrets/ci-lectica-token";
        guest = "macos";
        cpus = 6;
        memoryMiB = 8192;
        ttlSeconds = 7200;
      };
      # renai's iOS build (Xcode's iOS SDK; compile-only, no simulator), label
      # ci-desu-renai-macos-x64; private like the desu-renai pool.
      desu-renai-macos = {
        organization = "desu-renai";
        runnerGroup = "Default";
        tokenFile = "/var/lib/secrets/ci-desu-renai-token";
        guest = "macos";
        cpus = 6;
        memoryMiB = 8192;
        ttlSeconds = 7200;
      };
      # Windows (docs/windows-ci.md), labels ci-<pool>-x64.
      cheesetool-windows = {
        repository = "blockgameentity/cheesetool";
        tokenFile = "/var/lib/secrets/ci-cheesetool-token";
        guest = "windows";
        memoryMiB = 8192;
      };
      examwatcher-windows = {
        priority = 0;
        organization = "ExamWatcher";
        runnerGroup = "Self-hosted CI";
        tokenFile = "/var/lib/secrets/ci-examwatcher-token";
        guest = "windows";
        memoryMiB = 8192;
        ttlSeconds = 14400;
      };
      # ExamWatcher's private repositories (desktop's macOS CI), label
      # ci-examwatcher-macos-x64; private like the examwatcher pool.
      examwatcher-macos = {
        priority = 0;
        organization = "ExamWatcher";
        runnerGroup = "Self-hosted CI";
        tokenFile = "/var/lib/secrets/ci-examwatcher-token";
        guest = "macos";
        cpus = 6;
        memoryMiB = 8192;
        ttlSeconds = 14400;
      };
    } // builtins.listToAttrs (map (name: {
      # Two additional renai Linux pools. Named to sort after every other
      # pool, because a pool's tap and address come from its alphabetical position and
      # a new name in the middle would renumber (and re-snapshot) the pools after it.
      inherit name;
      value = {
        organization = "desu-renai";
        runnerGroup = "Default";
        tokenFile = "/var/lib/secrets/ci-desu-renai-token";
        memoryMiB = 6144;
        ttlSeconds = 14400;
      };
    }) [ "renai-2" "renai-3" ]) // {
      # A second renai macOS pool: iOS and the two darwin builds (which cidre ties to
      # Xcode) are three macOS jobs per push. Named to sort last, as above.
      renai-macos-2 = {
        organization = "desu-renai";
        runnerGroup = "Default";
        tokenFile = "/var/lib/secrets/ci-desu-renai-token";
        guest = "macos";
        cpus = 6;
        memoryMiB = 8192;
        ttlSeconds = 7200;
      };
    } // builtins.listToAttrs (map (name: {
      # Icebreak (desicebreak/icebreak, public) builds its nightly on pushes to `nightly`:
      # Linux, Windows and macOS packages. Two base controllers and a burst slot
      # share ci-icebreak-x64. With guest zstd zramSwap, 8 GiB gives ~12 GiB effective RAM
      # for WebRTC + thin LTO while letting 4 VMs coexist. Named x-* to sort last.
      inherit name;
      value = {
        extraSlots = if name == "x-icebreak-1" then 1 else 0;
        repository = "desicebreak/icebreak";
        trust = "public";
        tokenFile = "/var/lib/secrets/ci-icebreak-token";
        labels = [ "self-hosted" "Linux" "X64" "ci-icebreak-x64" ];
        memoryMiB = 8192;
        ttlSeconds = 14400;
      };
    }) [ "x-icebreak-1" "x-icebreak-2" ]) // {
      # Icebreak's macOS build (universal .app), label ci-icebreak-macos-x64.
      x-icebreak-macos = {
        repository = "desicebreak/icebreak";
        trust = "public";
        tokenFile = "/var/lib/secrets/ci-icebreak-token";
        guest = "macos";
        labels = [ "self-hosted" "macOS" "X64" "ci-icebreak-macos-x64" ];
        cpus = 6;
        memoryMiB = 8192;
        ttlSeconds = 14400;
      };
    } // {
      # ExamWatcher/scap is public (other projects build on it), so the examwatcher pools
      # refuse it. Same place in the queue as the rest of ExamWatcher. Named to sort last,
      # as above.
      y-scap = {
        priority = 0;
        extraSlots = 2;
        repository = "ExamWatcher/scap";
        trust = "public";
        tokenFile = "/var/lib/secrets/ci-scap-token";
        labels = [ "self-hosted" "Linux" "X64" "ci-scap-x64" ];
        memoryMiB = 6144;
        ttlSeconds = 7200;
      };
      y-scap-macos = {
        priority = 0;
        repository = "ExamWatcher/scap";
        trust = "public";
        tokenFile = "/var/lib/secrets/ci-scap-token";
        guest = "macos";
        labels = [ "self-hosted" "macOS" "X64" "ci-scap-macos-x64" ];
        cpus = 6;
        memoryMiB = 8192;
        ttlSeconds = 7200;
      };
    } // builtins.listToAttrs (map (name: {
      # Mirrordweller (blockgameentity/mirrordweller, public) builds its nightly on pushes to
      # `nightly`: AppImages, Windows, two APKs and, below, macOS and iOS. Two base controllers
      # and a burst slot share ci-mirrordweller-x64. Named to sort last, as above.
      inherit name;
      value = {
        extraSlots = if name == "z-mirrordweller-1" then 1 else 0;
        repository = "blockgameentity/mirrordweller";
        trust = "public";
        tokenFile = "/var/lib/secrets/ci-mirrordweller-token";
        labels = [ "self-hosted" "Linux" "X64" "ci-mirrordweller-x64" ];
        memoryMiB = 6144;
        ttlSeconds = 7200;
      };
    }) [ "z-mirrordweller-1" "z-mirrordweller-2" ]) // {
      z-mirrordweller-macos = {
        repository = "blockgameentity/mirrordweller";
        trust = "public";
        tokenFile = "/var/lib/secrets/ci-mirrordweller-token";
        guest = "macos";
        labels = [ "self-hosted" "macOS" "X64" "ci-mirrordweller-macos-x64" ];
        cpus = 6;
        memoryMiB = 8192;
        ttlSeconds = 7200;
      };
    };
    # Reserve roughly 10 GiB of the 46 GiB host for production and the OS.
    # With guest zramSwap, 5x 6 GiB Linux VMs (35 GiB) or 4 VMs with icebreak/macOS fit.
    memoryBudgetMiB = 36864;
    cpuBudget = 20;
    blockedIPv4File = "/var/lib/secrets/ci-blocked-ipv4";
  };
  # Keep the whole repository on the encrypted pool, outside mergerfs,
  # NFS and cloud tiering. Never initialize over a missing repository.
  desu.backup = {
    enable = true;
    repository = "/srv/restic/desu";
  };
  services.restic.backups.desu.initialize = lib.mkForce false;
  systemd.services.restic-backups-desu.unitConfig.RequiresMountsFor = [
    config.desu.backup.repository
  ];
  # Identity first (Discord -> Authentik -> OIDC for Zipline). Until the
  # data disks are migrated, /srv/storage is a plain directory on the root NVMe;
  # move it to the pool and drop requireStoragePool = false once that exists.
  # Left over from ntfy (removed 2026-12-14): its data and secrets. Drop once deployed.
  systemd.tmpfiles.rules = [
    "R /var/lib/ntfy-sh"
    "R /var/lib/private/ntfy-sh"
    "r /var/lib/secrets/ntfy.env"
    "r /var/lib/secrets/ntfy-password"
    "r /home/desu/.config/hub/ntfy.token"
  ];
  # status.desu.re: sites up or down, uptime, machines, disks and every
  # machine's graphs, behind Authentik (modules/monitoring.nix).
  desu.monitoring.enable = true;
  # The HDDs spin down (modules/disks.nix).
  desu.disks.enable = true;
  # vault.desu.re: Vaultwarden (modules/vaultwarden.nix).
  desu.vaultwarden.enable = true;
  # hub build: this machine compiles for the others too (modules/hub-fleet.nix).
  desu.hubFleet.buildServer = true;
  # The secrets of all of the above: `sudo hub-setup` (modules/hub-setup.nix).
  # nix.desu.re: the binary cache (modules/nix-cache.nix; once: sudo nix-cache-setup).
  desu.nixCache.enable = true;
  # The old daemon is stopped on switch. Publish the new directory only
  # after rsync succeeds. Later starts do not touch the HDD at all.
  systemd.services.atticd = {
    requires = [ "attic-storage.service" ];
    after = [ "attic-storage.service" ];
  };
  systemd.services.attic-storage = {
    unitConfig.RequiresMountsFor = [ "/srv" ];
    path = [ pkgs.rsync pkgs.util-linux config.systemd.package ];
    serviceConfig = {
      Type = "oneshot";
      TimeoutStartSec = "infinity";
      IOSchedulingClass = "idle";
    };
    script = ''
      dest=${lib.escapeShellArg config.desu.nixCache.storage}
      if [ -d "$dest" ]; then exit 0; fi
      if [ -e /var/lib/secrets/atticd.env ]; then
        systemctl start srv-attic.mount
        mountpoint -q /srv/attic
        install -d -m0750 "$dest.partial"
        rsync -a --chown=atticd:atticd /srv/attic/ "$dest.partial/"
        mv -T "$dest.partial" "$dest"
      else
        install -d -m0750 -o atticd -g atticd "$dest"
      fi
    '';
  };
  desu.hosting = {
    requireStoragePool = false;
    authentik = true;
    zipline = true;
    ziplineRoot = "/srv/zipline";
  };
  # The 1 TB HDD, encrypted, at /srv/bulk (modules/bulk.nix, scripts/bulk-setup.sh).
  desu.bulk = {
    enable = true;
    # The pool also carries Zipline (every upload, big ones included); grow it
    # with scripts/pool-add-drive.sh and an extraDevices line.
    mounts."/srv/zipline" = "@zipline";
    mounts."/srv/restic" = "@restic";
    # Read only during the one-time NVMe migration. Keep for rollback.
    mounts."/srv/attic" = "@attic";
    hddDevice = "/dev/disk/by-id/ata-WDC_WD10EZEX-21WN4A0_WCC6Y6SZJYLR-part1";
    # Disks that join /srv/bulk with their own Btrfs and the files already on
    # them (2026-12-14): Seagate 4 TB HDD, Samsung 840 EVO 500 GB. The 850 EVO
    # 250 GB ("vrchat") left the pool the same day: its Unity project moved to
    # the desktop's NVMe, and the disk became the worker's system disk.
    branches = {
      cold = "/dev/disk/by-uuid/3d9c5b6c-90e4-499a-b8f8-fe62e29653cf";
      games = "/dev/disk/by-uuid/1675acd0-ef92-4dcb-88ed-6d8ecefe27bb";
    };
    # /srv/bulk over NFS on the tailnet: desktop, laptop (modules/bulk-client.nix).
    share.clients = [
      "100.91.128.79"
      "100.97.84.3"
    ];
    # Both encrypted branches stay accessible. Automatic moves are disabled
    # so the optional subscription never becomes the only copy.
    cloud = {
      remotes = {
        gdrive20.rcPort = 5581;
        gdrive4.rcPort = 5582;
      };
      tierFrom = [ ];
    };
  };
  users.users.desu.hashedPasswordFile = "/var/lib/secrets/desu-password-hash";
  # Pinned to what runs on the old server today (inventory 2026-11-27).
  # Held back, and left out of the weekly image updates (update.yml): from
  # sha256:4d318d7e1a00 (2026-12) it refuses to start without
  # OVERLEAF_INVITE_TOKEN_SECRET, and it is a big version jump. Back up Mongo first.
  desu.images.overleaf = "rigon/sharelatex-full@sha256:7fadaaf023399671b0393db00753f4f0747c8da7c612c1c63dee423de0487fa9"; # tag latest-shell-escape
  # Overleaf's database and cache, pinned to the images running on desu
  # (`podman inspect`, 2026-12-09) so a pull can never move them under the data.
  desu.images.mongo = "docker.io/library/mongo@sha256:2e7d41a1f44c2298ee549ab9be485f1e09fc80864b39d55b2a738d7bd8651208"; # tag 7.0
  desu.images.redis = "docker.io/library/redis@sha256:7f7d30b7fdd09467bac58198a1f166dd69789d348d4fe859cccb20e0cf287fbe"; # tag 7.4-alpine
  desu.ttmlCookies = "/var/lib/secrets/youtube-cookies.txt";
  desu.images.ttml = "git.desu.re/registry/ttml-fixer@sha256:fd37459a9056e2a0a6886d3dcb1835a126a726f5c9decb747425db4d79e04584";
  desu.images.spar = "git.desu.re/registry/spar-bot@sha256:112572aae8761b908626decf0632611c8b875b33e7eb6c49edf364af25d4567a";
  # Discord <-> Fluxer bridge (modules/bifrost.nix).
  desu.bifrost.image = "docker.io/kartoffelchipss/bifrost@sha256:126bfbcf408ca8adbfcc3c7ee54d8d3fc41c66a647a85e56a631417e2dd094d2"; # tag latest (1.7.6)
}
