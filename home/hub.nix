# Hub fleet client and tailnet services.
{
  config,
  lib,
  pkgs,
  osConfig ? { },
  ...
}:
let
  role = config.desu.hub.role;
  hub = pkgs.desu.hub;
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
  );
  launcher = pkgs.writeShellScript "hub" ''
    fleet=""
    case "$1" in
      run|jobs|cancel|top|cache|health|_fleet-agent|_fleet-rpc) fleet=1 ;;
      logs) [[ $2 =~ ^[0-9]+$ ]] && fleet=1 ;;
      deploy) case "$2" in status|history|rollback|stage|plan|diff) fleet=1 ;; esac ;;
    esac
    if [[ -n $fleet ]]; then
      export HUB_NATIVE=${lib.getExe hub}
      export PATH=${
        lib.makeBinPath [
          pkgs.bubblewrap
          pkgs.util-linux
          pkgs.libnotify
          pkgs.git
          pkgs.openssh
          pkgs.coreutils
          pkgs.bash
        ]
      }:"$PATH"
      export HUB_JOB_PATH=${
        lib.makeBinPath [
          pkgs.coreutils
          pkgs.bash
          pkgs.git
          pkgs.python3
          pkgs.gnumake
          pkgs.gcc
          pkgs.cargo
          pkgs.rustc
        ]
      }
      exec ${pkgs.python3}/bin/python3 ${../scripts/hub_fleet.py} "$@"
    fi
    exec -a hub ${lib.getExe hub} "$@"
  '';
  wrapped =
    pkgs.runCommand "hub-${hub.version}"
      {
        nativeBuildInputs = [ pkgs.makeWrapper ];
        inherit (hub) meta;
      }
      ''
        makeWrapper ${if isLinux then launcher else lib.getExe hub} $out/bin/hub --argv0 hub ${flags}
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
    description = "Fleet role for Hub services.";
  };

  config = lib.mkMerge [
    { home.packages = [ wrapped ]; }
    (lib.mkIf (isLinux && nodes.nodes ? ${osConfig.networking.hostName or ""}) {
      systemd.user.services.hub-agent = {
        Unit.Description = "Report fleet health and pull isolated background jobs";
        Service = {
          ExecStart = "${wrapped}/bin/hub _fleet-agent";
          Environment = "PATH=/etc/profiles/per-user/desu/bin:/run/current-system/sw/bin";
          Restart = "always";
          RestartSec = 10;
          Nice = 15;
          CPUWeight = 10;
          IOWeight = 10;
          MemoryMax = "6G";
          TasksMax = 512;
        };
        Install.WantedBy = [ "default.target" ];
      };
    })
    # deploy-rs: `deploy -s .#desu` from the workstations (flake.nix, docs/deploy.md).
    (lib.mkIf (role == "client" && isLinux) { home.packages = [ pkgs.deploy-rs ]; })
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
    (lib.mkIf (role == "hub") {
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
    })
  ];
}
