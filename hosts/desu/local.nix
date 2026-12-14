# Deployment-specific values. Never put secret VALUES in this file.
{ ... }: {
  services.disposableRunners = {
    # These pools are trust = "private" (the default): the controller refuses jobs if a
    # repository is public or an organization group allows public repositories. A
    # public repository gets its own trust = "public" pool instead (ci/README.md).
    pools = {
      desu-renai = {
        organization = "desu-renai";
        runnerGroup = "Default";
        tokenFile = "/var/lib/secrets/ci-desu-renai-token";
        memoryMiB = 8192;
      };
      examwatcher = {
        organization = "ExamWatcher";
        # Private repositories only; explicitly exclude any public repositories.
        runnerGroup = "Self-hosted CI";
        tokenFile = "/var/lib/secrets/ci-examwatcher-token";
        memoryMiB = 8192;
      };
      cheesetool = {
        repository = "blockgameentity/cheesetool";
        tokenFile = "/var/lib/secrets/ci-cheesetool-token";
        memoryMiB = 8192;
      };
      pawchive-downloader = {
        repository = "blockgameentity/pawchive_downloader";
        tokenFile = "/var/lib/secrets/ci-pawchive-downloader-token";
        memoryMiB = 8192;
      };
    };
    # Four concurrent 8 GiB VMs on the 48 GiB host leave memory for services.
    # Real origin IP(s), one CIDR per line, never written to git or the Nix store.
    blockedIPv4File = "/var/lib/secrets/ci-blocked-ipv4";
  };
  # The sites' data (Authentik, Forgejo, Overleaf, PostgreSQL, ...) stays live
  # on the NVMe; every night restic copies it, encrypted, into the pool
  # (/srv/bulk/backups/desu), whose old files then move to the cloud: the
  # Vault's second, off-site copy (docs/storage-plan.md). The key comes from
  # `sudo bulk-cloud-setup`.
  desu.backup = {
    enable = true;
    repository = "/srv/bulk/backups/desu";
  };
  systemd.services.restic-backups-desu.unitConfig.RequiresMountsFor = [ "/srv/bulk" ];
  # Identity first (Discord -> Authentik -> OIDC for Zipline). Until the
  # data disks are migrated, /srv/storage is a plain directory on the root NVMe;
  # move it to the pool and drop requireStoragePool = false once that exists.
  # status.desu.re: Gatus behind the Authentik login (modules/status.nix).
  desu.status.enable = true;
  # ntfy.desu.re: alerts and hub notices on the phone (modules/ntfy.nix).
  desu.ntfy.enable = true;
  # grafana.desu.re: every machine's graphs, behind Authentik (modules/monitoring.nix).
  desu.monitoring.enable = true;
  # scrutiny.desu.re: every machine's disks; the HDDs spin down (modules/disks.nix).
  desu.disks.enable = true;
  # vault.desu.re: Vaultwarden (modules/vaultwarden.nix).
  desu.vaultwarden.enable = true;
  # hub build: this machine compiles for the others too (modules/hub-fleet.nix).
  desu.hubFleet.buildServer = true;
  # The secrets of all of the above: `sudo hub-setup` (modules/hub-setup.nix).
  # nix.desu.re: the binary cache (modules/nix-cache.nix; once: sudo nix-cache-setup).
  desu.nixCache.enable = true;
  desu.hosting = {
    requireStoragePool = false;
    authentik = true;
    zipline = true;
    ziplineRoot = "/srv/zipline";
    # The workstations' shared folder (mounted at /mnt/desu); its wallpapers/
    # folder feeds their slideshow. Tailnet names: the desktop is "desktop-1"
    # there, not "desktop".
    nfs = true;
    nfsClients = [
      "desktop-1.taile365fb.ts.net"
      "laptop.taile365fb.ts.net"
    ];
  };
  # The 1 TB HDD, encrypted, at /srv/bulk (modules/bulk.nix, scripts/bulk-setup.sh).
  desu.bulk = {
    enable = true;
    # The pool also carries Zipline (every upload, big ones included); grow it
    # with scripts/pool-add-drive.sh and an extraDevices line.
    mounts."/srv/zipline" = "@zipline";
    # The binary cache's chunks (modules/nix-cache.nix).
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
    # Google Drive, encrypted, as the cold tier (modules/bulk-cloud.nix): old
    # files from the HDDs move there when a disk passes 85%.
    cloud = {
      remotes = {
        gdrive20.rcPort = 5581;
        gdrive4.rcPort = 5582;
      };
      tierFrom = [
        "hdd"
        "cold"
      ];
    };
  };
  users.users.desu.hashedPasswordFile = "/var/lib/secrets/desu-password-hash";
  # Pinned to what runs on the old server today (inventory 2026-11-27).
  desu.images.overleaf = "rigon/sharelatex-full@sha256:7fadaaf023399671b0393db00753f4f0747c8da7c612c1c63dee423de0487fa9"; # tag latest-shell-escape
  # Overleaf's database and cache, pinned to the images running on desu
  # (`podman inspect`, 2026-12-09) so a pull can never move them under the data.
  desu.images.mongo = "docker.io/library/mongo@sha256:9cd8fe3671ece58fce719a18daf16aab516a971f5f5ba59bed330ae10778c20f"; # tag 7.0
  desu.images.redis = "docker.io/library/redis@sha256:7f7d30b7fdd09467bac58198a1f166dd69789d348d4fe859cccb20e0cf287fbe"; # tag 7.4-alpine
  desu.ttmlCookies = "/var/lib/secrets/youtube-cookies.txt";
  desu.images.ttml = "git.desu.re/registry/ttml-fixer@sha256:fd37459a9056e2a0a6886d3dcb1835a126a726f5c9decb747425db4d79e04584";
  desu.images.spar = "git.desu.re/registry/spar-bot@sha256:112572aae8761b908626decf0632611c8b875b33e7eb6c49edf364af25d4567a";
}
