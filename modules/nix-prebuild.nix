# Warm the private workstation cache from main, without switching generations.
{ config, pkgs, ... }:
let
  repo = "blockgameentity/nixos-config";
  token = "/var/lib/secrets/attic-push.token";
  server = "http://desu.${(import ./hub-nodes.nix).tailnet}:8099";
in
{
  systemd.timers.nix-prebuild = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "6min";
      OnCalendar = "*:0/15";
    };
  };
  systemd.services.nix-prebuild = {
    description = "Prebuild desktop and laptop generations for private Attic";
    requires = [ "desmonika-nix-tokens.service" ];
    after = [ "desmonika-nix-tokens.service" "tailscaled.service" ];
    unitConfig.ConditionPathExists = token;
    path = [ config.nix.package pkgs.attic-client pkgs.git ];
    serviceConfig = {
      Type = "oneshot";
      DynamicUser = true;
      StateDirectory = "nix-prebuild";
      CacheDirectory = "nix-prebuild";
      RuntimeDirectory = "nix-prebuild";
      RuntimeDirectoryMode = "0700";
      LoadCredential = [
        "token:${token}"
        "nix.conf:/run/desmonika-nix/nix.conf"
      ];
      Nice = 19;
      IOSchedulingClass = "idle";
      TimeoutStartSec = "8h";
      PrivateTmp = true;
      ProtectHome = true;
    };
    script = ''
      set -euo pipefail
      export HOME=$CACHE_DIRECTORY XDG_CONFIG_HOME=$RUNTIME_DIRECTORY
      export NIX_USER_CONF_FILES="$CREDENTIALS_DIRECTORY/nix.conf"
      read -r rev _ < <(git ls-remote --exit-code https://github.com/${repo}.git refs/heads/main)
      [[ "$rev" =~ ^[0-9a-f]{40}$ ]]
      failed=0
      for host in desktop laptop; do
        stamp="$STATE_DIRECTORY/$host"
        if [[ -f "$stamp" && $(cat "$stamp") == "$rev" ]]; then continue; fi
        echo "Prebuilding $host at $rev"
        root="$RUNTIME_DIRECTORY/$host"
        if nix build --builders "" --max-jobs 1 --cores 2 --no-write-lock-file \
          --out-link "$root" "github:${repo}/$rev#nixosConfigurations.$host.config.system.build.toplevel" &&
          attic login --set-default local ${server} "$(cat "$CREDENTIALS_DIRECTORY/token")" >/dev/null &&
          attic push local:workstations "$(readlink -f "$root")"; then
          echo "$rev" > "$stamp"
        else
          failed=1
        fi
      done
      exit "$failed"
    '';
  };
}
