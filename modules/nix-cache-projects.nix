# nix.desu.re, part two: every flake of my GitHub owners, built on desu as it
# changes, so the workstations (and anyone, for the public ones) download
# instead of building.
#
# Every 15 minutes (scripts/nix-cache-projects.sh): list the repositories of
# `owners` (archived ones aside); for each whose default branch moved since
# last time and has a flake.nix at the root or in nix/, build
#   packages.x86_64-linux.*  devShells.x86_64-linux.*  checks.x86_64-linux.*
# of each of those flakes
# and push their whole build closure: the outputs and the intermediate
# derivations too (crane's dependency builds, vendored crates, node_modules),
# so a one-line change downloads the dependencies instead of rebuilding them.
# Paths cache.nixos.org has are not stored again.
#
# Which cache:
#   desu          (public)   a public repository whose locked inputs are all
#                            public;
#   workstations  (private)  a private repository, or a public one with a
#                            private input (its source would be in the closure;
#                            this repository is one: cheesetool, lectica, renai).
#                            Anything unclear counts as private.
#
# A failed build is reported in the journal and not tried again until the next
# commit; failing to reach GitHub or to push fails the unit (an alert), and the
# repository is tried again on the next run. The last commit dealt with, per
# repository: /var/lib/private/nix-cache-projects/rev/<owner>/<repo>; delete
# one (or rev/ itself) to build again: `sudo systemctl start nix-cache-projects`.
#
# Needs, both root-only:
#   /var/lib/secrets/attic-projects.token     made by `sudo nix-cache-setup`
#   /var/lib/secrets/nix-projects-github.conf by hand, mode 0600: one
#       fine-grained GitHub token per owner (a fine-grained token covers one
#       owner), "All repositories", read-only Contents (Metadata comes with
#       it), in Nix's own syntax on one line:
#         access-tokens = github.com/blockgameentity=github_pat_... github.com/desu-renai=github_pat_... github.com/O-Blocken=github_pat_... github.com/ExamWatcher=github_pat_... github.com/desicebreak=github_pat_...
#       (docs/secrets.md: not the gh login token.)
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.desu.nixCache.projects;
  tokenFile = "/var/lib/secrets/attic-projects.token";
  githubFile = "/var/lib/secrets/nix-projects-github.conf";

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
      }) [ "packages" "devShells" "checks" ]
    )
  '';

  script = pkgs.writeShellApplication {
    name = "nix-cache-projects";
    runtimeInputs = [
      config.nix.package
      pkgs.attic-client
      pkgs.coreutils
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
      default = config.desu.nixCache.enable;
      description = "Build every flake of `owners` as it changes and push it to nix.desu.re.";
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
    systemd.services.nix-cache-projects = {
      description = "Build every flake of my GitHub owners and push it to nix.desu.re";
      after = [
        "atticd.service"
        "network-online.target"
      ];
      wants = [ "network-online.target" ];
      unitConfig.ConditionPathExists = [
        tokenFile
        githubFile
      ];
      environment = {
        ATTIC_SERVER = "http://127.0.0.1:${toString config.desu.nixCache.port}";
        OWNERS = lib.concatStringsSep " " cfg.owners;
        EXCLUDE = lib.concatStringsSep " " cfg.exclude;
        SYSTEM = "x86_64-linux";
        OUTPUTS_NIX = "${outputsNix}";
      };
      serviceConfig = {
        Type = "oneshot";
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

    # The builds run in the Nix daemon, not in the unit above: keep them
    # behind the server's own work (live chat calls, Overleaf).
    nix.daemonCPUSchedPolicy = "batch";
    nix.daemonIOSchedClass = "best-effort";
    nix.daemonIOSchedPriority = 7;
  };
}
