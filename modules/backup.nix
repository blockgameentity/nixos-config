{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.desu.backup;
  # Data owners that must be quiesced for a consistent snapshot.
  # PostgreSQL and Vaultwarden make their own consistent logical/SQLite dumps
  # under /var/backup/{postgresql,vaultwarden}, so they stay online.
  units = [
    "fluxer.service"
    "podman-overleaf.service"
    "podman-overleaf-mongo.service"
    "podman-overleaf-redis.service"
    "podman-ttml-fixer-api.service"
    "podman-ttml-fixer-worker.service"
    "podman-spar-bot.service"
    "podman-bifrost.service"
    "forgejo.service"
  ];
  systemctl = "${config.systemd.package}/bin/systemctl";
  btrfs = "${pkgs.btrfs-progs}/bin/btrfs";
  mountpoint = "${pkgs.util-linux}/bin/mountpoint";
  snapDir = "/var/lib/restic-snapshots";
  stoppedState = "/run/restic-backups-desu/stopped-units";

  # Map live paths into their read-only btrfs subvolume snapshots so restic
  # reads frozen data after the services have already restarted. Relative globs
  # (e.g. `**/*.tmp`) are left untouched.
  mapSnapshotPath =
    p:
    if !cfg.btrfsSnapshots then
      p
    else if lib.hasPrefix "/var/lib/docker/" p then
      "${snapDir}/docker/${lib.removePrefix "/var/lib/docker/" p}"
    else if lib.hasPrefix "/srv/" p then
      "${snapDir}/srv/${lib.removePrefix "/srv/" p}"
    else if lib.hasPrefix "/" p then
      "${snapDir}/root${p}"
    else
      p;

  effectivePaths = map mapSnapshotPath cfg.paths;
  effectiveExcludes = map mapSnapshotPath cfg.exclude;

  prepareSnapshot = ''
    #!${pkgs.bash}/bin/bash
    set -euo pipefail
    export PATH=${lib.makeBinPath [ pkgs.coreutils ]}:$PATH

    snap=${lib.escapeShellArg snapDir}
    cleanup_snaps() {
      for sub in root srv docker; do
        if [ -e "$snap/$sub" ]; then
          ${btrfs} subvolume delete "$snap/$sub" || true
        fi
      done
    }

    stopped=()
    restart_units() {
      for u in "''${stopped[@]}"; do
        ${systemctl} start "$u" || true
      done
    }
    trap restart_units EXIT

    mkdir -p "$snap"
    chmod 0700 "$snap"
    cleanup_snaps

    # Quiesce only units that are actually running, take instant read-only
    # snapshots of the three state subvolumes (@, @srv, @docker), then let the
    # EXIT trap restart them before restic reads a single byte.
    for u in ${lib.escapeShellArgs units}; do
      if ${systemctl} is-active --quiet "$u"; then
        ${systemctl} stop "$u"
        stopped+=("$u")
      fi
    done

    sync
    ${btrfs} subvolume snapshot -r / "$snap/root"
    if ${mountpoint} -q /srv; then
      ${btrfs} subvolume snapshot -r /srv "$snap/srv"
    fi
    if ${mountpoint} -q /var/lib/docker; then
      ${btrfs} subvolume snapshot -r /var/lib/docker "$snap/docker"
    fi
  '';

  cleanupSnapshot = ''
    #!${pkgs.bash}/bin/bash
    set -euo pipefail
    snap=${lib.escapeShellArg snapDir}
    for sub in root srv docker; do
      if [ -e "$snap/$sub" ]; then
        ${btrfs} subvolume delete "$snap/$sub" || true
      fi
    done
  '';

  prepareOffline = ''
    #!${pkgs.bash}/bin/bash
    set -euo pipefail
    : > ${lib.escapeShellArg stoppedState}
    for u in ${lib.escapeShellArgs units}; do
      if ${systemctl} is-active --quiet "$u"; then
        ${systemctl} stop "$u"
        printf '%s\n' "$u" >> ${lib.escapeShellArg stoppedState}
      fi
    done
  '';

  cleanupOffline = ''
    #!${pkgs.bash}/bin/bash
    set -euo pipefail
    if [ -f ${lib.escapeShellArg stoppedState} ]; then
      while IFS= read -r u; do
        [ -n "$u" ] && ${systemctl} start "$u" || true
      done < ${lib.escapeShellArg stoppedState}
      ${pkgs.coreutils}/bin/rm -f ${lib.escapeShellArg stoppedState}
    fi
  '';

  # Emit only paths that exist so optional/uninitialized services never cause
  # restic to exit 3 (incomplete backup).
  existingPathsScript = ''
    #!${pkgs.bash}/bin/bash
    set -euo pipefail
    for p in ${lib.escapeShellArgs effectivePaths}; do
      if [ -e "$p" ]; then
        printf '%s\n' "$p"
      fi
    done
  '';

  # The restic module requires exactly one of repository/passwordFile or
  # environmentFile. A credentials file (S3/R2/B2) also carries
  # RESTIC_REPOSITORY and RESTIC_PASSWORD, so it replaces both options.
  usesRepository = cfg.repository != "";
in
{
  options.desu.backup = {
    enable = lib.mkEnableOption "nightly encrypted restic backups";
    btrfsSnapshots = lib.mkOption {
      type = lib.types.bool;
      default = config.desu.btrfs.enable or false;
      defaultText = lib.literalExpression "config.desu.btrfs.enable or false";
      description = ''
        Take instant read-only btrfs snapshots of `/`, `/srv` and
        `/var/lib/docker` during the quiesce window, restart services
        immediately, and run restic against the snapshots for near-zero
        downtime.
      '';
    };
    repository = lib.mkOption {
      type = lib.types.str;
      default = "";
      example = "sftp:backup@host:/srv/restic/desu";
      description = "restic repository URL when credentials come from passwordFile.";
    };
    passwordFile = lib.mkOption {
      type = lib.types.path;
      default = "/var/lib/secrets/restic-password";
      description = "Password file used with `repository`.";
    };
    environmentFile = lib.mkOption {
      type = lib.types.path;
      default = "/var/lib/secrets/restic.env";
      description = ''
        Used when `repository` is empty: source of RESTIC_REPOSITORY,
        RESTIC_PASSWORD and any S3/R2 credentials.
      '';
    };
    paths = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "/var/lib/secrets"
        "/srv/overleaf"
        "/srv/spar"
        "/srv/bifrost"
        "/srv/storage/authentik"
        "/var/lib/ttml-fixer"
        "/var/lib/forgejo"
        # The key that is Forgejo's .onion address.
        "/var/lib/tor/onion"
        # Vaultwarden: its data, and the consistent SQLite copy it makes each
        # night (modules/vaultwarden.nix).
        "/var/lib/vaultwarden"
        "/var/backup/vaultwarden"
        # Nightly pg_dumpall (Authentik, Zipline, Attic, Atuin) created at 03:00.
        "/var/backup/postgresql"
        # cheesetool reseed identity key only; the ~350 GB archive in the same
        # directory is re-downloadable and must not bloat the restic repo.
        "/var/lib/cheesetool-reseed/iroh-endpoint.key"
        # Fluxer's databases live in Docker volumes. The bundle in services/fluxer is
        # upstream's, so the project name `fluxer` still yields these prefixes; verify the
        # exact names with `docker volume ls` on the migrated host before trusting them.
        # valkey keeps nothing (`--save "" --appendonly no`) and edge-data only holds
        # certificates, so neither is worth snapshotting.
        "/var/lib/docker/volumes/fluxer_postgres-data/_data"
        "/var/lib/docker/volumes/fluxer_nats-data/_data"
        "/var/lib/docker/volumes/fluxer_meilisearch-data/_data"
        "/var/lib/docker/volumes/fluxer_seaweedfs-data/_data"
      ];
      description = "Paths to snapshot; nonexistent paths are skipped.";
    };
    exclude = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "/var/cache/ttml-fixer"
        "**/*.tmp"
        "**/_work"
      ];
      description = "Regenerable caches excluded from the snapshot.";
    };
    startAt = lib.mkOption {
      type = lib.types.str;
      default = "03:30";
    };
    retention = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "--keep-daily 7"
        "--keep-weekly 4"
        "--keep-monthly 6"
      ];
    };
    checkOpts = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "--read-data-subset=5%" ];
      description = "Arguments passed to `restic check` after each nightly backup.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = usesRepository || cfg.environmentFile != null;
        message = "desu.backup needs either `repository` (with passwordFile) or an environmentFile.";
      }
    ];

    # Consistent logical PostgreSQL dump (Authentik, Zipline, Attic, Atuin)
    # 30 minutes before restic snapshots /var/backup/postgresql.
    services.postgresqlBackup = lib.mkIf config.services.postgresql.enable {
      enable = true;
      backupAll = true;
      startAt = "*-*-* 03:00:00";
      location = "/var/backup/postgresql";
    };

    # No key yet (bulk-cloud-setup makes it): skip instead of failing.
    systemd.services.restic-backups-desu.unitConfig.ConditionPathExists =
      if usesRepository then cfg.passwordFile else cfg.environmentFile;

    services.restic.backups.desu = {
      paths = [ ];
      dynamicFilesFrom = existingPathsScript;
      exclude = effectiveExcludes;
      initialize = true;
      pruneOpts = cfg.retention;
      checkOpts = cfg.checkOpts;
      backupPrepareCommand = if cfg.btrfsSnapshots then prepareSnapshot else prepareOffline;
      backupCleanupCommand = if cfg.btrfsSnapshots then cleanupSnapshot else cleanupOffline;
      timerConfig = {
        OnCalendar = cfg.startAt;
        RandomizedDelaySec = "15m";
        Persistent = true;
      };
    }
    // (
      if usesRepository then
        {
          inherit (cfg) repository passwordFile;
        }
      else
        {
          inherit (cfg) environmentFile;
        }
    );
  };
}
