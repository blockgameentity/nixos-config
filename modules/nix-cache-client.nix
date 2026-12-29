# The workstations' side of nix.desu.re (modules/nix-cache.nix on desu).
#
# - Substitutes from both caches: `workstations` (private: everything the
#   the fleet has built, over Tailscale with this machine's token)
#   and `desu` (public: github.com/blockgameentity/pkgs).
# - Uploads what this machine builds to `workstations` as it builds it
#   (attic watch-store), so the other machine downloads it instead of
#   building it again. Paths cache.nixos.org has are skipped by the server.
#
# Once per machine, after desu ran `sudo nix-cache-setup` (or `sudo hub-setup`):
#   hub join
# which collects this machine's token from desu (~/hub-handoff/<host>/attic.token)
# into /var/lib/secrets, along with the rest of its secrets. Until then the
# private cache is skipped (no token) and the upload service does not start.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.desu.nixCacheClient;
  server = "http://${cfg.server}:8099";
  tokenFile = "/var/lib/secrets/attic-push.token";
  netrcFile = "/var/lib/secrets/attic-netrc";
in
{
  options.desu.nixCacheClient = {
    enable = lib.mkEnableOption "the nix.desu.re caches (substitute and upload)";
    server = lib.mkOption {
      type = lib.types.str;
      default = "desu.taile365fb.ts.net";
      description = "desu's tailnet name: Attic's own port, never through Cloudflare.";
    };
    publicKeys = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = import ./nix-cache-keys.nix;
      description = "The caches' public keys (printed by nix-cache-setup on desu).";
    };
  };

  config = lib.mkIf cfg.enable {
    nix.settings = {
      extra-substituters = [
        "${server}/workstations"
        "https://nix.desu.re/desu"
      ];
      extra-trusted-public-keys = lib.attrValues cfg.publicKeys;
      # The private cache's token (`machine <server> password <token>`); a
      # missing file is skipped.
      netrc-file = netrcFile;
      # desu out of reach (laptop away from the tailnet) costs seconds, not minutes.
      connect-timeout = 5;
      # A broken or truncated download from a cache builds the path here
      # instead of failing the whole build.
      fallback = true;
    };

    systemd.services.attic-upload = {
      description = "Upload what this machine builds to the workstations cache";
      wantedBy = [ "multi-user.target" ];
      after = [
        "network-online.target"
        "tailscaled.service"
      ];
      wants = [ "network-online.target" ];
      unitConfig.ConditionPathExists = tokenFile;
      path = [
        pkgs.attic-client
        pkgs.getent
      ];
      serviceConfig = {
        LoadCredential = "token:${tokenFile}";
        DynamicUser = true;
        RuntimeDirectory = "attic-upload";
        RuntimeDirectoryMode = "0700";
        Restart = "always";
        RestartSec = 60;
        Nice = 10;
        IOSchedulingClass = "idle";
      };
      script = ''
        export HOME=$RUNTIME_DIRECTORY XDG_CONFIG_HOME=$RUNTIME_DIRECTORY
        # Wait for MagicDNS instead of failing: a switch restarts tailscaled
        # right before starting this, and a failed start fails the switch.
        until getent hosts ${cfg.server} >/dev/null; do sleep 2; done
        attic login --set-default desu ${server} "$(cat "$CREDENTIALS_DIRECTORY/token")" >/dev/null
        exec attic watch-store desu:workstations
      '';
    };

    environment.systemPackages = [ pkgs.attic-client ];
  };
}
