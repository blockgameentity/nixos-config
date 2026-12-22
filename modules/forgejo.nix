{ config, lib, pkgs, ... }:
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
  registryPort = 5000;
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

  desu.edge.proxies.${domain}.port = port;

  # The container registry (git.desu.re/OWNER/IMAGE): TTML and SPAR live in
  # the private organization `registry` (scripts/publish-image.sh, made by
  # `sudo hub-setup`). Pulls go through git.desu.re; pushes come over the
  # tailnet to this port instead, because Cloudflare refuses request bodies
  # over 100 MB and image layers are bigger. Login tokens are still issued at
  # git.desu.re (the registry's token realm is ROOT_URL).
  services.forgejo.settings.packages.ENABLED = true;
  services.caddy.virtualHosts."http://:${toString registryPort}".extraConfig = ''
    @registry path /v2 /v2/*
    handle @registry {
      reverse_proxy 127.0.0.1:${toString port}
    }
    respond 404
  '';
  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ registryPort ];

  # Pull mirrors of everything on GitHub: services/forgejo/github-mirror.sh
  # creates the missing ones once a day and keeps their visibility equal to
  # GitHub's; Forgejo then fetches each mirror every 8 hours by itself. The
  # owners are public names; the tokens live in /var/lib/secrets/github-mirror/
  # (root, 0700; see the script header for which files and scopes).
  systemd.services.github-mirror = {
    description = "Create Forgejo pull mirrors for every GitHub repository";
    after = [ "forgejo.service" "network-online.target" ];
    wants = [ "network-online.target" ];
    requires = [ "forgejo.service" ];
    environment = {
      FORGEJO_API = "http://127.0.0.1:${toString port}/api/v1";
      MIRROR_OWNERS = lib.concatStringsSep " " [
        "blockgameentity"
        "desu-re"
        "ExamWatcher"
        "O-Blocken"
        "desu-renai"
        "desicebreak"
      ];
    };
    serviceConfig = {
      Type = "oneshot";
      ExecStart = lib.getExe (pkgs.writeShellApplication {
        name = "github-mirror";
        runtimeInputs = with pkgs; [ coreutils curl jq ];
        text = builtins.readFile ../services/forgejo/github-mirror.sh;
      });
      # Every file in the directory becomes credential github-mirror_<file>.
      LoadCredential = "github-mirror:/var/lib/secrets/github-mirror";
      DynamicUser = true;
      PrivateTmp = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      NoNewPrivileges = true;
    };
  };
  systemd.timers.github-mirror = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "daily";
      RandomizedDelaySec = "1h";
      Persistent = true;
    };
  };
}
