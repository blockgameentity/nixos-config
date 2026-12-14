# The workstations' side of nix.desu.re (modules/nix-cache.nix on desu).
#
# - Substitutes from both caches: `workstations` (private: everything the
#   desktop and laptop have built, over Tailscale with this machine's token)
#   and `desu` (public: github.com/blockgameentity/pkgs).
# - Uploads what this machine builds to `workstations` as it builds it
#   (attic watch-store), so the other machine downloads it instead of
#   building it again. Paths cache.nixos.org has are skipped by the server.
#
# Once per machine, after desu ran `sudo nix-cache-setup`:
#   sudo nix-cache-join
# which collects this machine's token from desu (~/attic-handoff/<host>.token,
# deleted there afterwards) into /var/lib/secrets. Until then the private cache
# is skipped (no token) and the upload service does not start.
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
  host = config.networking.hostName;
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
      path = [ pkgs.attic-client ];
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
        attic login --set-default desu ${server} "$(cat "$CREDENTIALS_DIRECTORY/token")" >/dev/null
        exec attic watch-store desu:workstations
      '';
    };

    environment.systemPackages = [
      pkgs.attic-client
      (pkgs.writeShellApplication {
        name = "nix-cache-join";
        runtimeInputs = [
          pkgs.coreutils
          config.services.tailscale.package
          config.systemd.package
          pkgs.sudo
        ];
        text = ''
          [ "$(id -u)" = 0 ] || { echo "run it with sudo" >&2; exit 1; }
          user=''${SUDO_USER:-${config.desu.primaryUser}}
          tmp=$(mktemp); trap 'rm -f "$tmp"' EXIT
          # As the invoking user: Tailscale SSH knows them, not root.
          # The redirect is meant to stay root's: the token lands in a root-only file.
          # shellcheck disable=SC2024
          if ! sudo -u "$user" tailscale ssh desu@${lib.head (lib.splitString "." cfg.server)} "cat ~/attic-handoff/${host}.token" > "$tmp" || [ ! -s "$tmp" ]; then
            echo "no token for ${host} on desu (~/attic-handoff/${host}.token): run 'sudo nix-cache-setup' there first" >&2
            exit 1
          fi
          install -d -m 0700 /var/lib/secrets
          install -m 0600 "$tmp" ${tokenFile}
          (umask 077; printf 'machine %s\npassword %s\n' ${cfg.server} "$(cat "$tmp")" > ${netrcFile})
          sudo -u "$user" tailscale ssh desu@${lib.head (lib.splitString "." cfg.server)} "rm -f ~/attic-handoff/${host}.token; rmdir ~/attic-handoff 2>/dev/null; true"
          systemctl restart attic-upload.service
          systemctl --no-pager --lines=3 status attic-upload.service || true
          echo "joined: substitutes from both caches, uploads new builds to workstations"
        '';
      })
    ];
  };
}
