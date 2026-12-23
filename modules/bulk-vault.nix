# desu only. Keep the 5 TiB account independent of the optional 20 TiB tier.
{ config, pkgs, ... }:
let
  sources = [
    "/mnt/bulk/hdd"
    "/mnt/bulk/cold"
    "/mnt/bulk/games"
  ];
  lowPriority = {
    Type = "oneshot";
    Nice = 15;
    IOSchedulingClass = "idle";
    UMask = "0077";
    PrivateTmp = true;
    ProtectHome = true;
    NoNewPrivileges = true;
  };
in
{
  systemd.services.bulk-history = {
    description = "Read-only hourly, daily and monthly bulk snapshots";
    unitConfig.RequiresMountsFor = sources;
    path = with pkgs; [
      btrfs-progs
      util-linux
      coreutils
    ];
    serviceConfig = lowPriority // {
      StateDirectory = "bulk-history";
      StateDirectoryMode = "0700";
    };
    script = builtins.readFile ../scripts/bulk-history.sh;
  };
  systemd.timers.bulk-history = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "hourly";
      Persistent = true;
    };
  };
  systemd.services.bulk-vault = {
    description = "Versioned encrypted bulk and server backups on permanent Drive";
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    unitConfig.RequiresMountsFor = sources ++ [ config.desu.backup.repository ];
    path = with pkgs; [
      restic
      rclone
      jq
      util-linux
      coreutils
    ];
    serviceConfig = lowPriority // {
      CacheDirectory = "bulk-vault";
      RuntimeDirectory = "bulk-vault";
      TimeoutStartSec = "infinity";
      ProtectSystem = "strict";
      # restic copy needs a temporary lock on the source.
      ReadWritePaths = [ config.desu.backup.repository ];
      LoadCredential = [ "rclone.conf:/var/lib/secrets/rclone.conf" ];
      Restart = "on-failure";
      RestartSec = "1h";
    };
    restartIfChanged = false;
    script = builtins.readFile ../scripts/bulk-vault.sh;
  };
  systemd.timers.bulk-vault = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "10min";
      OnCalendar = "*-*-* 05:45:00";
      Persistent = true;
    };
  };
}
