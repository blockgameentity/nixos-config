# hub (github.com/blockgameentity/hub, docs/hub.md): one command for all of my
# machines, and `mutq` (its queue: `mutq add OWNER/REPO` queues a cargo-mutants
# pass, Claude Code fixes the tests, a pull request comes out).
#
# Every machine gets it, with $HUB_CONFIG: the machines (modules/hub-nodes.nix)
# and which one this is. desu.hub.role:
#   hub     keeps the queue (pueue) and hands jobs to idle workers (a timer);
#   worker  runs the jobs the hub sends it;
#   client  forwards everything to the hub over Tailscale SSH (the default).
{
  config,
  lib,
  pkgs,
  osConfig ? { },
  ...
}:
let
  cfg = config.desu.mutq;
  role = config.desu.hub.role;
  runsJobs = role != "client";
  hub = pkgs.desu.hub; # github.com/blockgameentity/hub, via blockgameentity/pkgs
  nodes = import ../modules/hub-nodes.nix;
  isLinux = pkgs.stdenv.hostPlatform.isLinux;
  trustedBoot = osConfig.desu.trustedBoot or { enable = false; };
  hubConfig = pkgs.writeText "hub.json" (
    builtins.toJSON {
      inherit (nodes) hub nodes services;
      self = osConfig.networking.hostName or "client";
      # What hub's root commands need to know about this machine.
      host = {
        trusted_boot =
          if trustedBoot.enable then
            {
              device = osConfig.boot.initrd.luks.devices.cryptroot.device;
              pin = trustedBoot.tpmPin;
            }
          else
            null;
        cache_client = osConfig.desu.nixCacheClient.enable or false;
        build_server = osConfig.desu.hubFleet.buildServer or false;
        # Sends Nix builds to the fleet's builders (modules/hub-builder.nix):
        # `hub join` fetches their SSH key.
        nix_builder = isLinux && nodes.nodes ? ${osConfig.networking.hostName or ""};
      };
    }
  );
  flags = lib.escapeShellArgs (
    [
      "--set"
      "HUB_CONFIG"
      hubConfig
    ]
    # hub clip from a hotkey, where PATH is the session's.
    ++ lib.optionals isLinux [
      "--suffix"
      "PATH"
      ":"
      (lib.makeBinPath [ pkgs.wl-clipboard ])
    ]
    ++ lib.optionals runsJobs [
      "--set"
      "MUTQ_CLAUDE"
      (lib.getExe cfg.claudePackage)
      "--set-default"
      "MUTQ_JOBS"
      (toString cfg.jobs)
      "--set"
      "MUTQ_PROFILES"
      (pkgs.writeText "mutq-profiles.json" (builtins.toJSON cfg.profiles))
      # Jobs run from pueue (whose environment is whatever `mutq add` was
      # called with) or from the hub over SSH: name the tools the job itself
      # drives. cargo, cargo-mutants and nextest come from the profile
      # (home/rust.nix) or the repo's own dev shell.
      "--prefix"
      "PATH"
      ":"
      (lib.makeBinPath [
        pkgs.git
        pkgs.gh
        pkgs.pueue
        pkgs.openssh
        pkgs.coreutils
      ])
      "--suffix"
      "PATH"
      ":"
      "/etc/profiles/per-user/${config.home.username}/bin:/run/current-system/sw/bin"
    ]
  );
  wrapped =
    pkgs.runCommand "hub-${hub.version}"
      {
        nativeBuildInputs = [ pkgs.makeWrapper ];
        inherit (hub) meta;
      }
      ''
        # Both names: `mutq` is `hub queue` (the binary looks at its argv[0]).
        makeWrapper ${lib.getExe hub} $out/bin/hub --argv0 hub ${flags}
        makeWrapper ${lib.getExe hub} $out/bin/mutq --argv0 mutq ${flags}
      '';
in
{
  options.desu.hub.role = lib.mkOption {
    type = lib.types.enum [
      "client"
      "hub"
      "worker"
    ];
    default = "client";
    description = "What this machine does for hub: keep the queue, run its jobs, or neither.";
  };

  options.desu.mutq = {
    claudePackage = lib.mkOption {
      type = lib.types.package;
      description = "Claude Code, where queue jobs run.";
    };
    profiles = lib.mkOption {
      type = lib.types.listOf (lib.types.attrsOf lib.types.anything);
      default = [ ];
      description = ''
        Per-repository settings, first match wins (src/profile.rs in
        blockgameentity/hub, docs/mutq.md): `repos` (`Owner/repo` or
        `Owner/*`), `dir`, extra cargo-mutants `args`, cargo `env`, a
        `container` to build and test in, and `services` (throwaway containers
        whose ports `env` can use as `{name}`).
      '';
    };
    jobs = lib.mkOption {
      type = lib.types.ints.positive;
      default = 4;
      description = ''
        cargo-mutants --jobs: mutants built and tested at once. Each has its own
        build directory, so this costs disk and memory as well as cores.
      '';
    };
  };

  config = lib.mkMerge [
    { home.packages = [ wrapped ]; }
    # Files sent with `hub send --to THIS` (Taildrop) land in ~/Downloads.
    # Needs this user as Tailscale's operator (modules/hub-fleet.nix).
    (lib.mkIf (isLinux && osConfig ? services.tailscale) {
      systemd.user.services.hub-receive = {
        Unit.Description = "Receive files sent with hub send (Taildrop)";
        Service = {
          ExecStartPre = "${pkgs.coreutils}/bin/mkdir -p %h/Downloads";
          ExecStart = "${lib.getExe osConfig.services.tailscale.package} file get --wait --loop --conflict=rename %h/Downloads";
          Restart = "always";
          RestartSec = 30;
        };
        Install.WantedBy = [ "default.target" ];
      };
    })
    (lib.mkIf runsJobs {
      home.packages = [ cfg.claudePackage ];
    })
    (lib.mkIf (role == "hub") {
      # One job at a time per node is enforced by the pueue groups, which
      # `mutq add` creates.
      services.pueue.enable = true;
      # mutq jobs (cargo-mutants and every compile under it) are the lowest
      # priority on desu: SCHED_IDLE, nice 19 and idle IO, inherited by every
      # child, so Nix, deploys, CI and services always come first.
      systemd.user.services.pueued.Service = {
        Nice = 19;
        CPUSchedulingPolicy = "idle";
        IOSchedulingClass = "idle";
        CPUWeight = 1;
        IOWeight = 1;
      };
      # hub serve: wake and the shared clipboard for the other machines, on
      # the tailnet only (modules/hub-fleet.nix opens the port on tailscale0).
      systemd.user.services.hub-serve = {
        Unit.Description = "hub serve: wake and the shared clipboard, on the tailnet";
        Service = {
          ExecStart = "${wrapped}/bin/hub serve --listen 0.0.0.0:${toString nodes.ports.serve}";
          Restart = "always";
          RestartSec = 5;
        };
        Install.WantedBy = [ "default.target" ];
      };
      # A fixed socket path. pueue puts it in $XDG_RUNTIME_DIR when that is
      # set (the daemon, under systemd) and in its data directory when not
      # (Tailscale SSH sessions do not set it), so client and daemon missed
      # each other.
      services.pueue.settings.shared.unix_socket_path = "${config.xdg.dataHome}/pueue/pueue.socket";
      # Work stealing: idle workers take queued jobs, woken first.
      systemd.user.services.hub-balance = {
        Unit.Description = "Hand queued mutq jobs to idle nodes";
        Unit.After = [ "pueued.service" ];
        Service = {
          Type = "oneshot";
          ExecStart = "${wrapped}/bin/hub queue balance";
        };
      };
      systemd.user.timers.hub-balance = {
        Unit.Description = "Hand queued mutq jobs to idle nodes";
        Timer = {
          OnBootSec = "5m";
          OnUnitActiveSec = "3m";
        };
        Install.WantedBy = [ "timers.target" ];
      };
    })
  ];
}
