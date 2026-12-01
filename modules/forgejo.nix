{ config, lib, ... }:
# Public Forgejo at git.desu.re: anyone can browse public repositories, nobody
# can sign up. Accounts are created only by the site admin (Site Administration
# -> User Accounts -> Create, or `forgejo admin user create` below).
#
# The first (admin) account has to come from the CLI, since there is no signup:
#   sudo -u forgejo forgejo --work-path /var/lib/forgejo \
#     --config /var/lib/forgejo/custom/conf/app.ini \
#     admin user create --admin --username desu --email <you> --random-password
# (it prints the generated password; change it at first login).
#
# HTTPS only. Git over SSH would need a public port outside Cloudflare's proxy,
# i.e. a grey-cloud record that exposes the origin IP, so SSH is disabled.
let
  domain = "git.desu.re";
  port = 3030;
in
{
  services.forgejo = {
    enable = true;
    # SQLite: single-owner forge, and a plain file copy of /var/lib/forgejo
    # (with the unit stopped) is a complete backup; see modules/backup.nix.
    database.type = "sqlite3";
    lfs.enable = true;
    settings = {
      server = {
        DOMAIN = domain;
        ROOT_URL = "https://${domain}/";
        PROTOCOL = "http";
        HTTP_ADDR = "127.0.0.1";
        HTTP_PORT = port;
        DISABLE_SSH = true;
        LANDING_PAGE = "explore";
      };
      service = {
        # No self-service accounts of any kind: no signup form, no "Register"
        # button, and no account auto-created on an OpenID/OAuth login.
        DISABLE_REGISTRATION = true;
        SHOW_REGISTRATION_BUTTON = false;
        ALLOW_ONLY_EXTERNAL_REGISTRATION = false;
        # Public instance: anonymous visitors may view public repositories.
        REQUIRE_SIGNIN_VIEW = false;
        DEFAULT_KEEP_EMAIL_PRIVATE = true;
      };
      openid = {
        ENABLE_OPENID_SIGNIN = false;
        ENABLE_OPENID_SIGNUP = false;
      };
      oauth2_client.ENABLE_AUTO_REGISTRATION = false;
      session.COOKIE_SECURE = true;
      # Caddy on loopback is the only proxy Forgejo talks to; it rewrites
      # X-Forwarded-For to Cloudflare's CF-Connecting-IP (modules/edge.nix).
      security.REVERSE_PROXY_TRUSTED_PROXIES = "127.0.0.1/32,::1/128";
      mailer.ENABLED = false;
    };
  };

  # The module does not put the CLI on PATH; the bootstrap command above needs it.
  environment.systemPackages = [ config.services.forgejo.package ];

  services.caddy.virtualHosts.${domain}.extraConfig = ''
    @notCloudflare not remote_ip ${lib.concatStringsSep " " config.desu.edge.cloudflareRanges}
    respond @notCloudflare 403
    reverse_proxy 127.0.0.1:${toString port} {
      header_up X-Forwarded-For {http.request.header.CF-Connecting-IP}
      header_up X-Real-IP {http.request.header.CF-Connecting-IP}
    }
  '';
}
