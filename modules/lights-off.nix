# Case, motherboard and RAM lighting off, always: at boot, after sleep and
# whenever the controller (re)appears on USB. Covers the HP OMEN case and
# Kingston FURY RAM (desktop) and the ASUS Aura motherboard controller (desu).
{ pkgs, ... }:
{
  # The RAM's lighting is on the SMBus.
  boot.kernelModules = [ "i2c-dev" ];
  systemd.services.lights-off = {
    description = "Turn off case and motherboard lighting";
    after = [ "systemd-modules-load.service" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.python3}/bin/python3 -I ${./lights-off.py}";
      Restart = "on-failure";
      RestartSec = "5s";
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateNetwork = true;
      NoNewPrivileges = true;
    };
    startLimitIntervalSec = 60;
    startLimitBurst = 5;
  };
  # The device pulls the service in, so boot order and replugging both work.
  services.udev.extraRules = ''
    ACTION=="add", SUBSYSTEM=="hidraw", ATTRS{idVendor}=="103c", ATTRS{idProduct}=="84fd", TAG+="systemd", ENV{SYSTEMD_WANTS}+="lights-off.service"
    ACTION=="add", SUBSYSTEM=="hidraw", ATTRS{idVendor}=="0b05", ATTRS{idProduct}=="1939", TAG+="systemd", ENV{SYSTEMD_WANTS}+="lights-off.service"
  '';
  # The lighting may come back on wake without a new USB device.
  powerManagement.resumeCommands = ''
    ${pkgs.systemd}/bin/systemctl --no-block restart lights-off.service
  '';
}
