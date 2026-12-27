# Deployment from Git (docs/deploy.md).
#
#   push to main ─► GitHub Actions `check` (eval gates + the VM boot test)
#                      │ green
#                      ▼
#   Desmonika (desu) moves `deploy` to that commit, fast-forward only
#                      │
#                      ▼
#   comin on each server pulls `deploy`, builds its own configuration and
#   switches to it
#
# `testing-<host>` (for example testing-desu) is comin's try-out branch: it is
# activated with `switch-to-configuration test`, so a reboot returns to
# `deploy`. It has to contain the current `deploy` commit (branch from it).
#
# deploy-rs is the manual way (`deploy -s .#desu` from a workstation, flake.nix
# `deploy.nodes`): it pushes a local build straight away and rolls back on its
# own if the host stops answering. comin leaves such a push alone until
# `deploy` next moves, then replaces it with that commit.
{
  config,
  lib,
  pkgs,
  comin,
  ...
}:
let
  cfg = config.desu.deploy;
  fleet = import ./hub-nodes.nix;
  repo = "blockgameentity/nixos-config";
  triage = config.desu.triage;
  exe = lib.getExe pkgs.desmonika;
  # Written by desmonika-nix-tokens; read by every `nix` that comin runs.
  tokens = "/run/desmonika-nix/nix.conf";
  hardening = {
    User = "desmonika";
    Group = "mutations";
    UMask = "0077";
    PrivateTmp = true;
    PrivateDevices = true;
    ProtectSystem = "strict";
    ProtectHome = true;
    NoNewPrivileges = true;
    LoadCredential = [
      "app-id:${triage.appIdFile}"
      "app-key:${triage.appKeyFile}"
    ];
  };
  online = {
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    unitConfig.ConditionPathExists = [
      triage.appIdFile
      triage.appKeyFile
    ];
  };
in
{
  imports = [ comin.nixosModules.comin ];

  options.desu.deploy = {
    enable = lib.mkEnableOption "pulling this machine's configuration from the deploy branch (comin)";
    readTokens = lib.mkOption {
      type = lib.types.bool;
      default = cfg.gate;
      description = "Mint read-only GitHub App tokens for private Nix inputs.";
    };
    gate = lib.mkEnableOption ''
      Desmonika's deploy gate on this machine: it moves the deploy branch to
      main once CI passed, and gives comin read tokens for the private flake
      inputs (needs the Desmonika GitHub App, desu.triage)'';
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        # comin's module takes pkgs.comin and no longer adds it by itself.
        nixpkgs.overlays = [ comin.overlays.default ];
        services.comin = {
          enable = true;
          remotes = [
            {
              name = "origin";
              url = "https://github.com/${repo}.git";
              branches.main.name = "deploy";
            }
          ];
          # Cold builds (a nixpkgs bump) can take a while on these machines.
          buildTimeout = 7200;
          # Prometheus on desu scrapes it (modules/monitoring.nix): on loopback
          # there, over the tailnet from the others.
          exporter.port = fleet.ports.comin;
        };
        networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ fleet.ports.comin ];
        # Tailscale SSH sessions live in tailscaled's cgroup. Restarting it
        # during a switch started over SSH (deploy-rs, nh) kills the switch
        # half-way: units stopped for it never come back (2026-12-17). A new
        # tailscaled takes effect at the next reboot or a manual restart.
        systemd.services.tailscaled.restartIfChanged = false;
      }

      (lib.mkIf (cfg.gate || cfg.readTokens) {
        users.groups.mutations = {};
        users.users.desmonika = { isSystemUser = true; group = "mutations"; };
      })

      (lib.mkIf cfg.gate {
        assertions = [
          {
            assertion = triage.enable;
            message = "desu.deploy.gate needs the Desmonika GitHub App (desu.triage.enable).";
          }
        ];

        # The gate. The webhook touches /run/ci-webhook/<sha256 of the
        # repository> on every workflow_job event, so it runs as soon as a CI
        # job of this repository finishes; the timer is the fallback.
        systemd.services.desmonika-deploy = online // {
          description = "Move the deploy branch to main once CI passed";
          serviceConfig = hardening // {
            Type = "oneshot";
            StateDirectory = "desmonika";
            StateDirectoryMode = "0750";
            ExecStart = "${exe} deploy ${repo}";
            TimeoutStartSec = "5min";
          };
        };
        systemd.timers.desmonika-deploy = {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnBootSec = "2min";
            OnUnitInactiveSec = "10min";
          };
        };
        systemd.paths.desmonika-deploy = {
          wantedBy = [ "multi-user.target" ];
          pathConfig.PathChanged = "/run/ci-webhook/${builtins.hashString "sha256" (lib.toLower repo)}";
        };

      })

      (lib.mkIf cfg.readTokens {
        # Read-only installation tokens for every account the App is installed
        # on, so comin can fetch private inputs (cheesetool, ...) without a
        # long-lived token on disk. They last an hour; refreshed every 30 min.
        systemd.services.desmonika-nix-tokens = online // {
          description = "Refresh the GitHub read tokens comin's Nix uses";
          serviceConfig = hardening // {
            Type = "oneshot";
            RuntimeDirectory = "desmonika-nix";
            RuntimeDirectoryMode = "0700";
            RuntimeDirectoryPreserve = true;
            ExecStart = "${exe} nix-tokens ${tokens}";
          };
        };
        systemd.timers.desmonika-nix-tokens = {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnBootSec = "1min";
            OnUnitActiveSec = "30min";
          };
        };
        # Root (comin) reads it regardless of the 0700 directory. A missing
        # file is ignored, so public inputs keep working without it.
        systemd.services.comin = {
          environment.NIX_USER_CONF_FILES = tokens;
          wants = [ "desmonika-nix-tokens.service" ];
          after = [ "desmonika-nix-tokens.service" ];
        };
      })
    ]
  );
}
