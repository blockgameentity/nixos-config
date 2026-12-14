# ntfy.desu.re: push notifications to the phone (and the desktop's browser).
#
# Topics: `alerts` (failed units and failing disks on any machine,
# modules/hub-fleet.nix), `hub` (deploy results, `hub notify`). Nobody reads
# or writes without logging in (deny-all). The account and the publishing
# token are declared through the environment file, made by `sudo hub-setup`:
#   NTFY_AUTH_USERS   desu:<bcrypt hash>:admin   (the phone logs in with it)
#   NTFY_AUTH_TOKENS  desu:<tk_...>:hub serve   (hub serve publishes with it)
# Machines never hold the token: they post to hub serve on the tailnet
# (POST /notify), which adds it (~/.config/hub/ntfy.token on desu).
#
# Phone: the ntfy app, server https://ntfy.desu.re, user desu and the password
# hub-setup printed; subscribe to `alerts` and `hub`.
{ config, lib, ... }:
let
  cfg = config.desu.ntfy;
  port = 2585;
in
{
  options.desu.ntfy = {
    enable = lib.mkEnableOption "ntfy at ntfy.desu.re";
    host = lib.mkOption {
      type = lib.types.str;
      default = "ntfy.desu.re";
    };
  };

  config = lib.mkIf cfg.enable {
    services.ntfy-sh = {
      enable = true;
      environmentFile = "/var/lib/secrets/ntfy.env";
      settings = {
        base-url = "https://${cfg.host}";
        listen-http = "127.0.0.1:${toString port}";
        behind-proxy = true;
        # Caddy sets X-Forwarded-For to Cloudflare's CF-Connecting-IP.
        proxy-forwarded-header = "X-Forwarded-For";
        auth-file = "/var/lib/ntfy-sh/user.db";
        auth-default-access = "deny-all";
        cache-file = "/var/lib/ntfy-sh/cache.db";
        cache-duration = "72h";
        enable-login = true;
        enable-signup = false;
        # iOS gets instant delivery only through ntfy.sh's push relay (it
        # carries a message ID, not the message).
        upstream-base-url = "https://ntfy.sh";
      };
    };
    # Without its users the server would come up open to nobody but useless:
    # wait for hub-setup to write them.
    systemd.services.ntfy-sh.unitConfig.ConditionPathExists = "/var/lib/secrets/ntfy.env";

    desu.edge.proxies.${cfg.host} = {
      inherit port;
      extraConfig = ''header Cache-Control "no-store"'';
    };
  };
}
