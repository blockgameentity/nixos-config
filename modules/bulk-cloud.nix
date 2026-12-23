# Cloud drives as the cold tier of /srv/bulk (modules/bulk.nix, docs/storage-plan.md).
#
# Each Google Drive account is an rclone crypt remote: file contents and names
# are encrypted on desu before they leave it. `rclone mount` shows each one at
# /mnt/bulk/<name>, a branch of the mergerfs pool that never receives new files
# directly (=NC). Every night `hub cloud tier` moves the least recently used
# files from local disks above `targetPercent` to the cloud, keeping their
# paths: /srv/bulk shows the same tree, reading a moved file downloads it
# through the mount's cache.
#
# rclone's built-in OAuth client (no Google Cloud project): requests are paced
# (--tpslimit) and an account stops for the day at Google's 750 GB upload cap.
#
# Setup, once: on the desktop `bash ~/cloud-login.sh` (a browser sign-in per
# account; the tokens go to desu's ~/cloud-handoff), then on desu
# `sudo bulk-cloud-setup`, which writes /var/lib/secrets/rclone.conf with new
# encryption keys and shows them ONCE: without them the cloud copy cannot be
# read by anyone, you included.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.desu.bulk.cloud;
  rcloneConf = "/var/lib/secrets/rclone.conf";
  rclone = lib.getExe pkgs.rclone;
  names = lib.attrNames cfg.remotes;
  mountOf = name: "/mnt/bulk/${name}";
  # Pacing for rclone's shared OAuth client.
  pace = [
    "--tpslimit"
    "4"
    "--tpslimit-burst"
    "8"
    "--drive-chunk-size"
    "64M"
    "--drive-stop-on-upload-limit"
    "--retries"
    "5"
    "--low-level-retries"
    "20"
  ];
  tierConfig = pkgs.writeText "hub-cloud.json" (
    builtins.toJSON {
      inherit rclone;
      rcloneConfig = rcloneConf;
      rcloneFlags = pace;
      local = map (name: {
        inherit name;
        path = "/mnt/bulk/${name}";
      }) cfg.tierFrom;
      cloud = lib.mapAttrsToList (name: r: {
        inherit name;
        remote = "${name}:";
        mount = mountOf name;
        rc = "127.0.0.1:${toString r.rcPort}";
      }) cfg.remotes;
      inherit (cfg) targetPercent minAgeDays;
      minSizeBytes = 1048576;
      dailyBytes = 700 * 1000 * 1000 * 1000;
      state = "/var/lib/hub/cloud.json";
    }
  );
in
{
  options.desu.bulk.cloud = {
    remotes = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options.rcPort = lib.mkOption {
            type = lib.types.port;
            description = "The mount's remote control, on loopback (hub cloud tier refreshes it).";
          };
        }
      );
      default = { };
      example = {
        gdrive20.rcPort = 5581;
      };
      description = "Cloud drives (rclone crypt remotes of the same name) mounted as pool branches.";
    };
    tierFrom = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "hdd" ];
      description = "Local branches (/mnt/bulk/<name>) whose old files may move to the cloud.";
    };
    targetPercent = lib.mkOption {
      type = lib.types.ints.between 50 98;
      default = 85;
      description = "A local disk fuller than this sends old files to the cloud.";
    };
    minAgeDays = lib.mkOption {
      type = lib.types.ints.positive;
      default = 90;
      description = "Only files nobody has read or changed for this long move.";
    };
  };

  config = lib.mkIf (cfg.remotes != { }) {
    desu.bulk.noCreateBranches = map mountOf names;
    programs.fuse.userAllowOther = true;
    environment.systemPackages = [
      pkgs.rclone
      (pkgs.writeShellApplication {
        name = "bulk-cloud-setup";
        runtimeInputs = [
          pkgs.rclone
          pkgs.openssl
          pkgs.jq
          pkgs.coreutils
          config.systemd.package
        ];
        text = ''
          [ "$(id -u)" = 0 ] || { echo "run it with sudo" >&2; exit 1; }
          hand=/home/${config.desu.primaryUser}/cloud-handoff
          conf=${rcloneConf}
          umask 077
          touch "$conf"
          shown=""
          # Our own OAuth client (the desu-bulk Google Cloud project), handed over
          # with the sign-ins; without it, rclone's shared one.
          client=()
          if [ -s "$hand/client.json" ]; then
            client=(client_id="$(jq -r .client_id "$hand/client.json")" client_secret="$(jq -r .client_secret "$hand/client.json")")
          fi
          for name in ${lib.escapeShellArgs names}; do
            if rclone --config "$conf" listremotes | grep -qx "$name:"; then
              echo "$name: already set up"
              continue
            fi
            if [ ! -s "$hand/$name.token" ]; then
              echo "$name: no sign-in yet ($hand/$name.token): run ~/cloud-login.sh on the desktop" >&2
              continue
            fi
            pass=$(openssl rand -base64 36 | tr -d '\n')
            salt=$(openssl rand -base64 36 | tr -d '\n')
            rclone --config "$conf" config create "$name-drive" drive \
              scope=drive "''${client[@]}" token="$(cat "$hand/$name.token")" --non-interactive >/dev/null
            rclone --config "$conf" config create "$name" crypt \
              remote="$name-drive:desu-bulk" filename_encryption=standard \
              directory_name_encryption=true \
              password="$(rclone obscure "$pass")" password2="$(rclone obscure "$salt")" \
              --non-interactive >/dev/null
            rclone --config "$conf" mkdir "$name:"
            rm -f "$hand/$name.token"
            shown="$shown
            $name   password: $pass
            $name   salt:     $salt"
            systemctl restart "rclone-$name.service"
            echo "$name: set up and mounted at /mnt/bulk/$name"
          done
          if ! ls "$hand"/*.token >/dev/null 2>&1; then rm -f "$hand/client.json"; fi
          rmdir "$hand" 2>/dev/null || true
          # The site backups' key (modules/backup.nix), shown with the rest.
          rp=${config.desu.backup.passwordFile}
          if ${lib.boolToString config.desu.backup.enable} && [ ! -s "$rp" ]; then
            openssl rand -base64 36 | tr -d '\n' > "$rp"
            shown="$shown
            backups restic password: $(cat "$rp")"
            echo "made the backup key $rp"
          fi
          if [ -n "$shown" ]; then
            echo
            echo "SAVE THESE NOW (password manager). They are the only way to read the"
            echo "cloud copy; they are also in $conf on desu, nowhere else."
            echo "$shown"
            echo
            read -rp "Type 'saved' once they are stored safely: " ok
            [ "$ok" = saved ] || echo "Not confirmed: they are still in $conf."
            clear
          fi
        '';
      })
    ];

    systemd.tmpfiles.rules = lib.concatMap (name: [
      "d ${mountOf name} 0755 root root -"
      "d /var/cache/rclone/${name} 0700 root root -"
    ]) names;

    systemd.services =
      lib.mapAttrs' (
        name: r:
        lib.nameValuePair "rclone-${name}" {
          description = "${name}, encrypted, at ${mountOf name}";
          wantedBy = [ "multi-user.target" ];
          after = [ "network-online.target" ];
          wants = [ "network-online.target" ];
          unitConfig.ConditionPathExists = rcloneConf;
          path = [ "/run/wrappers" ];
          serviceConfig = {
            Type = "notify";
            # Immutable while nothing is mounted on it: an offline cloud drive
            # can never have files land on the system disk underneath.
            ExecStartPre = "-${pkgs.bash}/bin/sh -c '${pkgs.util-linux}/bin/mountpoint -q ${mountOf name} || ${pkgs.e2fsprogs}/bin/chattr +i ${mountOf name}'";
            ExecStart = lib.escapeShellArgs (
              [
                rclone
                "mount"
                "${name}:"
                (mountOf name)
                "--config"
                rcloneConf
                "--allow-other"
                "--uid"
                "1000"
                "--gid"
                "100"
                "--umask"
                "002"
                "--vfs-cache-mode"
                "full"
                "--cache-dir"
                "/var/cache/rclone/${name}"
                "--vfs-cache-max-size"
                "100G"
                "--vfs-cache-max-age"
                "72h"
                "--dir-cache-time"
                "1000h"
                "--poll-interval"
                "1m"
                "--rc"
                "--rc-addr"
                "127.0.0.1:${toString r.rcPort}"
                "--rc-no-auth"
              ]
              ++ pace
            );
            ExecStop = "/run/wrappers/bin/fusermount3 -u ${mountOf name}";
            Restart = "on-failure";
            RestartSec = 60;
          };
        }
      ) cfg.remotes
      // {
        hub-cloud-tier = {
          description = "Move old files from full local disks to the cloud";
          after = map (n: "rclone-${n}.service") names ++ [ "srv-bulk.mount" ];
          unitConfig.ConditionPathExists = rcloneConf;
          path = [ pkgs.coreutils ];
          serviceConfig = {
            Type = "oneshot";
            StateDirectory = "hub";
            ExecStart = "${lib.getExe pkgs.desu.hub} cloud tier --config ${tierConfig}";
            Nice = 19;
            IOSchedulingClass = "idle";
            TimeoutStartSec = "20h";
          };
        };
      };
    systemd.timers.hub-cloud-tier = lib.mkIf (cfg.tierFrom != [ ]) {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "*-*-* 01:00";
        Persistent = true;
      };
    };
    # `sudo hub cloud status` / `hub cloud tier --dry-run` without --config.
    environment.etc."hub/cloud.json".source = tierConfig;
  };
}
