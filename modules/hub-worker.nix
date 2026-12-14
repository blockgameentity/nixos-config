# A hub worker (docs/hub.md): runs the queue jobs the hub hands it, and
# sleeps when there are none. `hub idle` (every 5 minutes) suspends the machine
# once nothing has run for `idleMinutes`: no queue job, no Nix build, nobody
# logged in, low load. The hub wakes it with Wake-on-LAN when it has work
# (`hub queue balance`, `hub wake worker`).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.desu.hubWorker;
in
{
  options.desu.hubWorker = {
    enable = lib.mkEnableOption "this machine as a sleeping hub worker";
    idleMinutes = lib.mkOption {
      type = lib.types.ints.positive;
      default = 30;
    };
    wakeInterface = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "enp3s0";
      description = "Wired interface that listens for the magic packet (its MAC goes into modules/hub-nodes.nix).";
    };
  };

  config = lib.mkIf cfg.enable {
    networking.interfaces = lib.mkIf (cfg.wakeInterface != null) {
      ${cfg.wakeInterface}.wakeOnLan = {
        enable = true;
        policy = [ "magic" ];
      };
    };

    systemd.services.hub-idle = {
      description = "Suspend once idle for ${toString cfg.idleMinutes} minutes";
      path = [
        pkgs.coreutils # who
        config.systemd.package
      ];
      serviceConfig = {
        Type = "oneshot";
        StateDirectory = "hub";
        ExecStart = "${lib.getExe pkgs.desu.hub} idle --after ${toString cfg.idleMinutes}";
      };
    };
    systemd.timers.hub-idle = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "10m";
        OnUnitActiveSec = "5m";
      };
    };
    # After a wake, the idle clock starts over.
    powerManagement.resumeCommands = "rm -f /var/lib/hub/idle-since";
  };
}
