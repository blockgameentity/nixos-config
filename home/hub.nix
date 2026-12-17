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
  wrapped =
    pkgs.runCommand "hub-${hub.version}"
      {
        nativeBuildInputs = [ pkgs.makeWrapper ];
        inherit (hub) meta;
      }
      ''
        makeWrapper ${lib.getExe hub} $out/bin/hub --argv0 hub ${flags}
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
