# Disks on desu: quiet HDDs. Every machine's disk health is on status.desu.re
# (the smartctl exporters, modules/monitoring.nix); smartd on each machine
# runs the self-tests and logs problems to the journal.
#
# - The spinning disks (the WD 1 TB and the Seagate 4 TB of /srv/bulk) spin
#   down after 30 idle minutes. smartd leaves a sleeping disk asleep. The first
#   read after that waits a few seconds for the platters (Zipline, the cache).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.desu.disks;
in
{
  options.desu.disks = {
    enable = lib.mkEnableOption "HDD spin-down";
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
    # Spin-down timer of every rotational SATA disk, set by the drive itself.
    # -S 241..244 = 1..4 x 30 minutes. APM 127 lets drives that have APM honour
    # it (the WD Blue has none; its own call fails harmlessly).
    services.udev.extraRules = ''
      ACTION=="add|change", SUBSYSTEM=="block", KERNEL=="sd[a-z]", ATTR{queue/rotational}=="1", RUN+="${pkgs.hdparm}/bin/hdparm -B 127 /dev/%k"
      ACTION=="add|change", SUBSYSTEM=="block", KERNEL=="sd[a-z]", ATTR{queue/rotational}=="1", RUN+="${pkgs.hdparm}/bin/hdparm -S ${
        toString (240 + cfg.spindownMinutes / 30)
      } /dev/%k"
    '';
  };
}
