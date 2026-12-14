# vault.desu.re: Vaultwarden, the Bitwarden server (the Bitwarden apps and
# browser extension log in with server URL https://vault.desu.re).
#
# No sign-ups: `sudo hub-setup` invites the account by email (no mail is sent;
# the invitation lets that address register), then you create it in the app,
# which also picks the master password. That password never leaves the
# devices; the server only stores the encrypted vault.
#
# The admin page (/admin) is not reachable from the internet: Caddy answers
# 404 there. hub-setup talks to it on loopback with the token from
# /var/lib/secrets/vaultwarden.env (ADMIN_TOKEN, an Argon2 hash).
#
# Copies: Vaultwarden's own nightly SQLite backup goes to
# /var/backup/vaultwarden, and restic takes that and the data directory into
# the pool every night (modules/backup.nix), whose old files move on to the
# encrypted cloud. The apps keep an offline copy of the vault as well.
{ config, lib, ... }:
let
  cfg = config.desu.vaultwarden;
  port = 8222;
in
{
  options.desu.vaultwarden = {
    enable = lib.mkEnableOption "Vaultwarden at vault.desu.re";
    host = lib.mkOption {
      type = lib.types.str;
      default = "vault.desu.re";
    };
  };

  config = lib.mkIf cfg.enable {
    services.vaultwarden = {
      enable = true;
      dbBackend = "sqlite";
      backupDir = "/var/backup/vaultwarden";
      environmentFile = "/var/lib/secrets/vaultwarden.env";
      config = {
        DOMAIN = "https://${cfg.host}";
        ROCKET_ADDRESS = "127.0.0.1";
        ROCKET_PORT = port;
        SIGNUPS_ALLOWED = false;
        INVITATIONS_ALLOWED = true;
        INVITATION_ORG_NAME = "desu";
        SHOW_PASSWORD_HINT = false;
        PASSWORD_HINTS_ALLOWED = false;
        # Caddy puts Cloudflare's CF-Connecting-IP here (modules/edge.nix).
        IP_HEADER = "X-Real-IP";
        LOGIN_RATELIMIT_MAX_BURST = 5;
        ADMIN_RATELIMIT_MAX_BURST = 3;
      };
    };
    systemd.services.vaultwarden.unitConfig.ConditionPathExists = "/var/lib/secrets/vaultwarden.env";

    desu.edge.proxies.${cfg.host} = {
      inherit port;
      extraConfig = ''
        @admin path /admin /admin/*
        respond @admin 404
      '';
    };
  };
}
