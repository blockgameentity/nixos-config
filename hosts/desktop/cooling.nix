# HP's generic GM27 fan override is a no-op on 8A96 F.34. GM2C/GM2D
# are the desktop channel-type and RPM queries, verified on this board.
{ config, pkgs, ... }:
let
  kernel = config.boot.kernelPackages.kernel;
  driver = pkgs.stdenv.mkDerivation {
    pname = "omen-8a96";
    version = kernel.modDirVersion;
    dontUnpack = true;
    dontStrip = true;
    nativeBuildInputs = kernel.moduleBuildDependencies;
    buildPhase = ''
      cp ${./omen_8a96.c} omen_8a96.c
      echo 'obj-m := omen_8a96.o' > Makefile
      make -C ${kernel.dev}/lib/modules/${kernel.modDirVersion}/build \
        M="$PWD" ${pkgs.lib.escapeShellArgs kernel.commonMakeFlags} modules
    '';
    installPhase = ''
      make -C ${kernel.dev}/lib/modules/${kernel.modDirVersion}/build \
        M="$PWD" ${pkgs.lib.escapeShellArgs kernel.commonMakeFlags} \
        INSTALL_MOD_PATH="$out" INSTALL_MOD_DIR=extra DEPMOD=true modules_install
    '';
  };
in
{
  boot.extraModulePackages = [ driver ];
  boot.kernelModules = [
    "intel_tcc_cooling"
    "omen_8a96"
  ];
  environment.systemPackages = [ pkgs.lm_sensors ];

  # Keep full turbo available until the CPU reaches its thermal target.
  powerManagement.cpuFreqGovernor = "performance";
  systemd.services.desktop-cooling = {
    description = "Set i7-14700K hardware thermal target";
    wantedBy = [ "multi-user.target" ];
    after = [ "systemd-modules-load.service" ];
    before = [ "display-manager.service" ];
    serviceConfig = {
      Type = "oneshot";
      Restart = "on-failure";
      RestartSec = "5s";
    };
    script = ''
      # TjMax is 100 C. Leave seven degrees for transients below 90 C.
      # Device numbers can change across boots. Never change a stricter offset.
      found=false
      for dev in /sys/class/thermal/cooling_device*; do
        [[ $(< "$dev/type") == "TCC Offset" ]] || continue
        if (( $(< "$dev/cur_state") < 17 )); then
          echo 17 > "$dev/cur_state"
        fi
        (( $(< "$dev/cur_state") >= 17 )) || exit 1
        found=true
      done
      if ! "$found"; then
        echo "Intel TCC offset control unavailable" >&2
        exit 1
      fi
    '';
  };
  # Apply the temperature limit even if fan telemetry is unavailable. The
  # performance policy requires both protections and yields before sleep.
  systemd.services.desktop-cpu-power = {
    description = "OMEN fan curve and temperature-aware i7 package power";
    wantedBy = [ "multi-user.target" ];
    requires = [ "desktop-cooling.service" ];
    after = [ "desktop-cooling.service" ];
    conflicts = [ "sleep.target" ];
    before = [ "sleep.target" ];
    unitConfig = {
      ConditionPathExistsGlob = "/sys/devices/platform/omen-case-fans/hwmon/hwmon*/airflow";
      StartLimitIntervalSec = 60;
      StartLimitBurst = 3;
    };
    serviceConfig = {
      Type = "notify";
      ExecStart = "${pkgs.python3}/bin/python3 -I ${./cpu_power.py}";
      # Recover even after SIGKILL. Only undo limits the policy changed.
      ExecStopPost = pkgs.writeShellScript "restore-omen-power" ''
        set -eu
        pl1=/sys/class/powercap/intel-rapl:0/constraint_0_power_limit_uw
        pl2=/sys/class/powercap/intel-rapl:0/constraint_1_power_limit_uw
        if [[ -f "$RUNTIME_DIRECTORY/raised" && -e $pl1 ]] && (( $(< "$pl1") > 125000000 )); then
          echo 125000000 > "$pl1"
        fi
        if [[ -f "$RUNTIME_DIRECTORY/shortened" && -e $pl2 ]] && (( $(< "$pl2") == 195000000 )); then
          echo 253000000 > "$pl2"
        fi
        for fan in /sys/devices/platform/omen-case-fans/hwmon/hwmon*/airflow; do
          [[ -w "$fan" ]] || continue
          if [[ $SERVICE_RESULT == success ]]; then
            echo base > "$fan"
          else
            echo load > "$fan"
          fi
        done
      '';
      RuntimeDirectory = "desktop-cpu-power";
      RuntimeDirectoryMode = "0700";
      WatchdogSec = "10s";
      WatchdogSignal = "SIGKILL";
      TimeoutStopSec = "5s";
      Restart = "on-failure";
      RestartSec = "5s";
      NoNewPrivileges = true;
      PrivateDevices = true;
      PrivateTmp = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      ProtectKernelTunables = true;
      RestrictAddressFamilies = [ "AF_UNIX" ];
      ReadWritePaths = [
        "-/sys/devices/virtual/powercap/intel-rapl/intel-rapl:0/constraint_0_power_limit_uw"
        "-/sys/devices/virtual/powercap/intel-rapl/intel-rapl:0/constraint_1_power_limit_uw"
        "-/sys/devices/platform/omen-case-fans/hwmon"
      ];
    };
  };
  powerManagement.resumeCommands = ''
    ${pkgs.systemd}/bin/systemctl --no-block start desktop-cooling.service desktop-cpu-power.service
  '';
}
