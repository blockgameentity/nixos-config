# Disks on desu: health of every disk in the fleet, and quiet HDDs.
#
# - scrutiny.desu.re (behind the Authentik login): SMART history and
#   Backblaze-based failure odds for every machine's disks. Each machine's
#   collector (modules/hub-fleet.nix) reports here daily over the tailnet.
#   Failures themselves are pushed by smartd on that machine (ntfy, `alerts`).
# - The spinning disks (the WD 1 TB and the Seagate 4 TB of /srv/bulk) spin
#   down after 30 idle minutes. smartd leaves a sleeping disk asleep. The first
#   read after that waits a few seconds for the platters (Zipline, the cache).
{ config, lib, pkgs, ... }:
let
  cfg = config.desu.disks;
  fleet = import ./hub-nodes.nix;
  port = fleet.ports.scrutiny;
in
{
  options.desu.disks = {
    enable = lib.mkEnableOption "the Scrutiny dashboard and HDD spin-down";
    host = lib.mkOption {
      type = lib.types.str;
      default = "scrutiny.desu.re";
    };
    spindownMinutes = lib.mkOption {
      type = lib.types.enum [
        30
        60
        90
        120
      ];
      default = 30;
      description = "Idle time before a spinning disk stops (hdparm -S, in 30-minute steps).";
    };
  };

  config = lib.mkIf cfg.enable {
    services.scrutiny = {
      enable = true;
      # On every address so the other machines' collectors reach it; the
      # firewall opens the port on tailscale0 only (modules/hub-fleet.nix).
      settings.web.listen = {
        host = "0.0.0.0";
        inherit port;
      };
    };

    desu.edge.proxies.${cfg.host} = {
      inherit port;
      forwardAuth = true;
    };

    # Spin-down timer of every rotational SATA disk, set by the drive itself.
    # -S 241..244 = 1..4 x 30 minutes. APM 127 lets drives that have APM honour
    # it (the WD Blue has none; its own call fails harmlessly).
    services.udev.extraRules = ''
      ACTION=="add|change", SUBSYSTEM=="block", KERNEL=="sd[a-z]", ATTR{queue/rotational}=="1", RUN+="${pkgs.hdparm}/bin/hdparm -B 127 /dev/%k"
      ACTION=="add|change", SUBSYSTEM=="block", KERNEL=="sd[a-z]", ATTR{queue/rotational}=="1", RUN+="${pkgs.hdparm}/bin/hdparm -S ${toString (240 + cfg.spindownMinutes / 30)} /dev/%k"
    '';
  };
}
