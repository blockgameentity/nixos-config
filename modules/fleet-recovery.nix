{
  config,
  lib,
  pkgs,
  ...
}:
let
  server = config.networking.hostName == "desu";
  timer = time: {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = time;
      Persistent = true;
    };
  };
  # Read the restored dump on stdin. The disposable cluster has its own UID,
  # network namespace and private socket. It cannot reach production Postgres.
  drill = pkgs.writeShellScript "postgres-restore-drill" ''
    set -euo pipefail
    export PATH=${
      lib.makeBinPath [
        config.services.postgresql.package
        pkgs.coreutils
        pkgs.gzip
        pkgs.gnused
      ]
    }
    cd "$RUNTIME_DIRECTORY"
    export PGHOST="$PWD" PGUSER=postgres PGDATABASE=postgres
    cd "$(mktemp -d /tmp/drill.XXXXXXXX)"
    initdb -D db -U postgres --locale=en_US.UTF-8 >/dev/null
    pg_ctl -D db -l "$PWD/postgres.log" -o "-F -c listen_addresses= -k $PGHOST" -w start >/dev/null
    trap 'pg_ctl -D db -m immediate stop >/dev/null' EXIT
    # pg_dumpall creates the bootstrap role that initdb already created.
    gzip -dc | sed '/^CREATE ROLE postgres;$/d' |
      psql -X -q -v ON_ERROR_STOP=1 > /dev/null 2>restore.log || {
        echo "PostgreSQL restore failed (SQL and row data withheld)"
        exit 1
      }
    for db in authentik atuin atticd; do
      test "$(psql -XAt -d "$db" -c 'SELECT count(*) FROM pg_catalog.pg_stat_user_tables')" -gt 0
    done
    echo "PostgreSQL restore verified"
  '';
  base = {
    Type = "oneshot";
    Nice = 19;
    IOSchedulingClass = "idle";
    UMask = "0077";
    TimeoutStartSec = "2h";
    PrivateTmp = true;
  };
in
{
  config = lib.mkMerge [
    (lib.mkIf (config.networking.hostName == "worker") {
      services.prometheus.exporters.node.extraFlags = [
        "--collector.textfile.directory=/run/hub-watch"
      ];
      users.groups.hub-watch = { };
      users.users.hub-watch = {
        isSystemUser = true;
        group = "hub-watch";
      };
      systemd.timers.hub-watch = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "1min";
          OnUnitActiveSec = "1min";
        };
      };
      systemd.services.hub-watch = {
        description = "Check desu and backups independently from worker";
        serviceConfig = {
          Type = "oneshot";
          # A preserved DynamicUser directory lives under /run/private,
          # which neither node_exporter nor the SSH login can traverse.
          User = "hub-watch";
          NoNewPrivileges = true;
          PrivateTmp = true;
          ProtectSystem = "strict";
          RuntimeDirectory = "hub-watch";
          RuntimeDirectoryPreserve = "yes";
          RuntimeDirectoryMode = "0755";
          UMask = "0022";
          ProtectHome = true;
          TimeoutStartSec = 45;
          ExecStart = "${pkgs.python3}/bin/python3 ${../scripts/hub_watch.py}";
        };
      };
      users.groups.hub-export = { };
      users.users.hub-export = {
        isSystemUser = true;
        group = "hub-export";
        extraGroups = [ "mutations" ];
      };
      systemd.timers.worker-export = timer "*-*-* 01:45:00";
      systemd.services.worker-export = {
        description = "Snapshot Desmonika history, mutation cache and reports";
        serviceConfig = base // {
          User = "hub-export";
          StateDirectory = "hub-export";
          StateDirectoryMode = "0750";
          ProtectHome = true;
          ProtectSystem = "strict";
          PrivateNetwork = true;
          NoNewPrivileges = true;
        };
        path = [
          pkgs.acl
          pkgs.sqlite
          pkgs.gnutar
          pkgs.gzip
        ];
        script = ''
          set -euo pipefail
          cd "$STATE_DIRECTORY"
          tmp=$(mktemp -d)
          trap 'rm -rf "$tmp"' EXIT
          for pair in desmonika/history desmonika-worker/mutants; do
            name=''${pair##*/}
            sqlite3 -readonly "/var/lib/$pair.sqlite" ".timeout 20000" ".backup $tmp/$name.sqlite"
            test "$(sqlite3 -readonly "$tmp/$name.sqlite" 'PRAGMA integrity_check')" = ok
          done
          date +%s >"$tmp/timestamp"
          tar -czf "$tmp/export" -C "$tmp" timestamp history.sqlite mutants.sqlite \
            -C /var/lib/desmonika-worker reports
          setfacl -m u:desu:rx .
          setfacl -m u:desu:r "$tmp/export"
          mv "$tmp/export" current.tar.gz
        '';
      };
    })
    (lib.mkIf server {
      systemd.paths.hub-warm = {
        wantedBy = [ "multi-user.target" ];
        pathConfig.PathChanged = "/run/ci-webhook/push";
      };
      systemd.services.hub-warm = {
        description = "Notify worker of a GitHub push without delaying CI";
        serviceConfig = {
          Type = "oneshot";
          User = "desu";
          ExecStart = "${pkgs.openssh}/bin/ssh -o BatchMode=yes -o StrictHostKeyChecking=yes -o ConnectTimeout=5 desu@worker 'true > /run/hub-warm'";
        };
      };
      systemd.timers.worker-backup = timer "*-*-* 02:15:00";
      systemd.services.worker-backup = {
        description = "Pull worker snapshot over Tailscale SSH into encrypted restic";
        unitConfig.RequiresMountsFor = [ config.desu.backup.repository ];
        serviceConfig = base // {
          StateDirectory = "hub-worker-backup";
          StateDirectoryMode = "0700";
        };
        path = [
          pkgs.util-linux
          pkgs.gnutar
          pkgs.gzip
        ];
        script = ''
          set -euo pipefail
          cd "$STATE_DIRECTORY"
          trap 'rm -f incoming worker.tar.gz' EXIT
          runuser -u desu -- ${pkgs.openssh}/bin/ssh -o BatchMode=yes -o ConnectTimeout=10 \
            -o StrictHostKeyChecking=yes desu@worker cat /var/lib/hub-export/current.tar.gz >incoming
          stamp=$(tar -xOzf incoming timestamp)
          [[ $stamp =~ ^[0-9]{10}$ ]]
          age=$(( $(date +%s) - stamp ))
          (( age >= 0 && age < 86400 ))
          mv incoming worker.tar.gz
          /run/current-system/sw/bin/restic-desu backup --tag worker "$PWD/worker.tar.gz"
        '';
      };
      systemd.timers.fleet-restore-test = timer "Sun *-*-* 05:30:00";
      systemd.services.fleet-restore-test = {
        description = "Verify real restic restores of PostgreSQL, Vaultwarden and worker";
        unitConfig.RequiresMountsFor = [ config.desu.backup.repository ];
        serviceConfig = base // {
          RuntimeDirectory = "fleet-restore";
          RuntimeDirectoryMode = "0700";
        };
        path = [
          pkgs.sqlite
          pkgs.gnutar
          pkgs.gzip
          pkgs.jq
          pkgs.systemd
        ];
        script = ''
          set -euo pipefail
          cd "$RUNTIME_DIRECTORY"
          restic=/run/current-system/sw/bin/restic-desu
          root=/var/lib/restic-snapshots/root/var/backup
          latest=$("$restic" snapshots --json --path "$root/postgresql" | jq -er 'max_by(.time).id // empty')
          "$restic" dump "$latest" "$root/vaultwarden/db.sqlite3" >vault.sqlite
          test -s vault.sqlite
          test "$(sqlite3 -readonly vault.sqlite 'PRAGMA integrity_check')" = ok
          "$restic" dump latest --tag worker /var/lib/hub-worker-backup/worker.tar.gz >worker.tar.gz
          for f in history.sqlite mutants.sqlite; do
            tar -xOzf worker.tar.gz "$f" >"$f"
            test -s "$f"
            test "$(sqlite3 -readonly "$f" 'PRAGMA integrity_check')" = ok
          done
          tar -tzf worker.tar.gz reports >/dev/null
          "$restic" dump "$latest" "$root/postgresql/all.sql.gz" |
            systemd-run --pipe --wait --collect --unit=fleet-pg-restore \
              -p DynamicUser=yes -p PrivateNetwork=yes -p PrivateTmp=yes -p ProtectHome=yes \
              -p ProtectSystem=strict -p InaccessiblePaths=-/run/postgresql \
              -p RuntimeDirectory=pg-drill -p RuntimeDirectoryMode=0700 -p RuntimeMaxSec=90min \
              -p Nice=19 -p CPUQuota=150% -p MemoryMax=3G ${drill}
          echo "Verified snapshot $latest and worker archive in $SECONDS seconds"
        '';
      };
    })
  ];
}
