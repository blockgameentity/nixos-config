{ config, lib, pkgs, ... }:
# The Apple Silicon CI host: one disposable Tart VM per job (ci/mac.py, ci/README.md).
# Private repositories only; public ones use GitHub-hosted macOS runners.
let
  cfg = config.services.disposableMacRunner;

  # The GitHub runner, shared read-only into each guest. Upstream's tarball, since
  # the guest has no /nix/store. Bump with the release (GitHub refuses runners that
  # fall too far behind).
  runnerVersion = "2.339.0";
  runnerShare = pkgs.runCommand "actions-runner-share" { } ''
    mkdir $out
    cp ${pkgs.fetchurl {
      url = "https://github.com/actions/runner/releases/download/v${runnerVersion}/actions-runner-osx-arm64-${runnerVersion}.tar.gz";
      hash = "sha256-ZjwCuaI2r1nFYIOVLhng6KktthGPbda7V/ZbtACF0aA=";
    }} $out/actions-runner.tar.gz
  '';

  # Tart starts Softnet directly and needs it setuid root; a store path cannot be,
  # so activation installs this copy (group staff only) and the daemon finds it first.
  softnetDir = "/usr/local/libexec/desu-ci";

  settings = (pkgs.formats.json { }).generate "mac-runner.json" {
    inherit (cfg) repository tokenFile ttlSeconds image cpus memoryMiB labels blockedIPv4 blockedIPv4File;
    trust = "private";
    stateDir = "/Users/ci/ci-runner";
    tart = "tart";
    runnerDir = "${runnerShare}";
  };
in {
  options.services.disposableMacRunner = {
    enable = lib.mkEnableOption "disposable Tart VM runner for private repositories";
    repository = lib.mkOption { type = lib.types.strMatching "[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+"; default = "ExamWatcher/desktop"; };
    tokenFile = lib.mkOption { type = lib.types.str; default = "/Users/ci/.config/github-runner-token"; };
    ttlSeconds = lib.mkOption { type = lib.types.ints.positive; default = 7200; };
    image = lib.mkOption {
      type = lib.types.str;
      # Pinned by digest; Cirrus Labs' non-vanilla images carry the Tart guest agent.
      default = "ghcr.io/cirruslabs/macos-tahoe-base@sha256:f747a1980f560701c3f91ea5559371df4d12d2ff78a4b0bf34ba2d48135bb51a";
    };
    cpus = lib.mkOption { type = lib.types.ints.positive; default = 4; };
    memoryMiB = lib.mkOption { type = lib.types.ints.positive; default = 8192; };
    labels = lib.mkOption { type = lib.types.listOf lib.types.str; default = [ "self-hosted" "macOS" "ARM64" "ci-mac-private" ]; };
    blockedIPv4 = lib.mkOption { type = lib.types.listOf lib.types.str; default = [ ]; description = "Origin CIDRs the guest may not reach (Softnet already blocks private ranges)."; };
    blockedIPv4File = lib.mkOption { type = lib.types.nullOr lib.types.str; default = null; example = "/Users/ci/.config/ci-blocked-ipv4"; };
  };
  config = {
    nixpkgs.hostPlatform = "aarch64-darwin";
    # Tart and Softnet are FSL-1.1-ALv2 (source-available; free for this use).
    nixpkgs.config.allowUnfreePredicate = pkg: lib.elem (lib.getName pkg) [ "tart" "softnet" ];
    system.stateVersion = 6;
    nix.settings.experimental-features = [ "nix-command" "flakes" ];
    environment.systemPackages = with pkgs; [ git curl jq python3 tart ];
    users.knownUsers = [ "ci" ];
    users.users.ci = {
      name = "ci";
      uid = 503;
      home = "/Users/ci";
      shell = "/bin/bash";
    };
    system.activationScripts.ciRunner.text = lib.mkIf cfg.enable ''
      install -d -m 0700 -o ci -g staff /Users/ci
      install -d -m 0700 -o ci -g staff /Users/ci/ci-runner
      install -d -m 0700 -o ci -g staff /Users/ci/.config
      install -d -m 0755 -o root -g wheel ${softnetDir}
      install -m 4750 -o root -g staff ${pkgs.softnet}/bin/softnet ${softnetDir}/softnet
    '';
    assertions = [{
      assertion = !cfg.enable || cfg.blockedIPv4 != [ ] || cfg.blockedIPv4File != null;
      message = "Set services.disposableMacRunner.blockedIPv4File (or blockedIPv4) to the origin IPs before enabling CI.";
    }];
    launchd.daemons.ci-runner = lib.mkIf cfg.enable {
      path = [ softnetDir pkgs.tart pkgs.python3 "/usr/bin" "/bin" "/usr/sbin" "/sbin" ];
      serviceConfig = {
        ProgramArguments = [ "${pkgs.python3}/bin/python3" "${../../ci}/mac.py" (toString settings) ];
        UserName = "ci";
        RunAtLoad = true;
        KeepAlive = true;
        ThrottleInterval = 60;
        ProcessType = "Background";
        StandardOutPath = "/Users/ci/ci-runner.log";
        StandardErrorPath = "/Users/ci/ci-runner-error.log";
      };
    };
  };
}
