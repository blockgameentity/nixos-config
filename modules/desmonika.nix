{ pkgs, lib, config, ... }:
let
  owners = config.desu.triage.owners;
  # No CI queue on worker. Still require three free cores and a fresh sample.
  exe = lib.getExe (pkgs.desmonika.overrideAttrs (old: {
    patches = (old.patches or []) ++ [ ../patches/desmonika-worker.patch ];
  }));
  nativeLibs = [ pkgs.libxcb pkgs.libxkbcommon pkgs.openssl ];
  common = {
    Type = "oneshot";
    Group = "mutations";
    StateDirectoryMode = "0750";
    UMask = "0027";
    PrivateTmp = true;
    ProtectSystem = "strict";
    ProtectHome = true;
    NoNewPrivileges = true;
    PrivateDevices = true;
  };
in {
  config = {
    environment.systemPackages = [ (pkgs.writeShellScriptBin "desmonika-history" ''
      exec ${exe} history "$@"
    '') ];
    # Oneshot units are "activating" throughout their work, including uploads.
    systemd.services.hub-idle.serviceConfig.ExecCondition = pkgs.writeShellScript "background-idle" ''
      for unit in desmonika desmonika-worker nix-prebuild; do
        case "$(systemctl show -p ActiveState --value "$unit.service")" in
          inactive|failed) ;;
          *) rm -f /var/lib/hub/idle-since; exit 1 ;;
        esac
      done
    '';
    users.users.mutator = { isSystemUser = true; group = "mutations"; };
    systemd.tmpfiles.rules = [
      "d /var/lib/desmonika 0750 desmonika mutations -"
      "d /var/lib/desmonika-worker 0750 mutator mutations -"
    ];
    systemd.timers.desmonika = {
      wantedBy = [ "timers.target" ];
      timerConfig = { OnBootSec = "3min"; OnUnitInactiveSec = "5min"; };
    };
    systemd.paths.desmonika = {
      wantedBy = [ "multi-user.target" ];
      pathConfig.PathChanged = "/var/lib/desmonika-worker/result.json";
    };
    systemd.services.desmonika.unitConfig.ConditionPathExists = [
      config.desu.triage.appIdFile
      config.desu.triage.appKeyFile
      "/home/desu/.claude/.credentials.json"
    ];
    systemd.services.desmonika.serviceConfig = common // {
      User = "desmonika";
      StateDirectory = "desmonika";
      LoadCredential = [
        "app-id:${config.desu.triage.appIdFile}"
        "app-key:${config.desu.triage.appKeyFile}"
      ];
      ExecStart = "${exe} schedule ${lib.escapeShellArgs owners}";
      TimeoutStartSec = "10min";
    };
    systemd.paths.desmonika-worker = {
      wantedBy = [ "multi-user.target" ];
      pathConfig.PathChanged = "/var/lib/desmonika/job.json";
    };
    systemd.timers.desmonika-worker = {
      wantedBy = [ "timers.target" ];
      timerConfig = { OnBootSec = "4min"; OnUnitInactiveSec = "10min"; };
    };
    systemd.services.desmonika-worker = {
      restartIfChanged = false;
      unitConfig.ConditionPathExists = "/var/lib/desmonika/job.json";
      # Native dependencies of crates built outside a dev shell: GPUI's X11
      # libraries, openssl-sys (found through pkg-config) and xcb 0.8, whose
      # build script runs python3.
      environment.LIBRARY_PATH = lib.makeLibraryPath nativeLibs;
      environment.LD_LIBRARY_PATH = lib.makeLibraryPath nativeLibs;
      environment.PKG_CONFIG_PATH = lib.makeSearchPathOutput "dev" "lib/pkgconfig" nativeLibs;
      serviceConfig = common // {
        User = "mutator";
        StateDirectory = "desmonika-worker";
        LoadCredential = "claude:/home/desu/.claude/.credentials.json";
        ExecStart = "${pkgs.coreutils}/bin/env PATH=/etc/profiles/per-user/desu/bin:/run/current-system/sw/bin:${lib.makeBinPath [ pkgs.pkg-config pkgs.python3 ]} ${exe} worker";
        Nice = 19;
        CPUWeight = 1;
        IOWeight = 1;
        CPUQuota = "200%";
        MemoryMax = "6G";
        TimeoutStartSec = "3h";
        KillMode = "control-group";
      };
    };
  };
}
