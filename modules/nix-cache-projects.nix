# Warm development shells and dependency closures on worker with read-only
# GitHub App tokens. Only the private cache receives discovered outputs.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.desu.nixCache.projects;
  tokenFile = "/var/lib/secrets/attic-push.token";
  githubFile = "/run/desmonika-nix/nix.conf";

  # A flake's output names, by category: { packages = [ ... ]; ... }.
  outputsNix = pkgs.writeText "flake-outputs.nix" ''
    ref: system:
    let
      flake = builtins.getFlake ref;
    in
    builtins.listToAttrs (
      map (c: {
        name = c;
        value = builtins.attrNames ((flake.''${c} or { }).''${system} or { });
      }) [ "devShells" "packages" ]
    )
  '';

  script = pkgs.writeShellApplication {
    name = "nix-cache-projects";
    runtimeInputs = [
      config.nix.package
      pkgs.attic-client
      pkgs.coreutils
      pkgs.git
      pkgs.curl
      pkgs.gawk
      pkgs.gnugrep
      pkgs.gnused
      pkgs.jq
    ];
    text = builtins.readFile ../scripts/nix-cache-projects.sh;
  };
in
{
  options.desu.nixCache.projects = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Build every flake of `owners` as it changes and push it to the private cache.";
    };
    owners = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "blockgameentity"
        "desu-renai"
        "O-Blocken"
        "ExamWatcher"
        "desicebreak"
      ];
      description = "GitHub users and organizations whose repositories are all built.";
    };
    exclude = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        # A 1-2 GB image that changes with every nixpkgs bump, built by hand
        # when an installer is needed.
        "blockgameentity/nixos-config#packages.installer-iso"
        "blockgameentity/nixos-config#packages.ci-guest"
        # The Android emulator's shell: system images for a local emulator,
        # several GB of unfree paths cache.nixos.org doesn't hold, which no CI
        # job uses.
        "desicebreak/icebreak/nix#devShells.android-emulator"
      ];
      example = [
        "blockgameentity/zed"
        "ExamWatcher/chromeos#checks.vm-test"
      ];
      description = "Repositories (owner/repo) or single outputs (owner/repo#category.name) to leave out.";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.tmpfiles.rules = [ "f /run/hub-warm 0644 desu users -" ];
    systemd.paths.nix-cache-projects = {
      wantedBy = [ "multi-user.target" ];
      pathConfig.PathChanged = "/run/hub-warm";
    };
    systemd.services.nix-cache-projects = {
      description = "Warm private project packages and development shells";
      after = [
        "desmonika-nix-tokens.service"
        "network-online.target"
      ];
      wants = [ "network-online.target" ];
      requires = [ "desmonika-nix-tokens.service" ];
      unitConfig.ConditionPathExists = [
        tokenFile
        githubFile
      ];
      environment = {
        ATTIC_SERVER = "http://${config.desu.nixCacheClient.server}:8099";
        OWNERS = lib.concatStringsSep " " cfg.owners;
        EXCLUDE = lib.concatStringsSep " " cfg.exclude;
        SYSTEM = "x86_64-linux";
        OUTPUTS_NIX = "${outputsNix}";
      };
      serviceConfig = {
        Type = "oneshot";
        PrivateTmp = true;
        ProtectHome = true;
        NoNewPrivileges = true;
        CPUWeight = 1;
        IOWeight = 1;
        ExecStart = lib.getExe script;
        DynamicUser = true;
        LoadCredential = [
          "token:${tokenFile}"
          "github:${githubFile}"
        ];
        StateDirectory = "nix-cache-projects";
        CacheDirectory = "nix-cache-projects";
        RuntimeDirectory = "nix-cache-projects";
        RuntimeDirectoryMode = "0700";
        Nice = 19;
        IOSchedulingClass = "idle";
        # The first run builds everything (zed among it); a run that times
        # out keeps what it finished and the next one goes on from there.
        TimeoutStartSec = "12h";
      };
    };
    systemd.timers.nix-cache-projects = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "*:0/15";
        Persistent = true;
      };
    };

    # Nix daemon children carry the build cost. Keep them
    # behind foreground work.
    nix.daemonCPUSchedPolicy = "batch";
    nix.daemonIOSchedClass = "best-effort";
    nix.daemonIOSchedPriority = 7;
  };
}
