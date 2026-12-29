{ config, lib, pkgs, ... }:
# Forgejo as a Tor onion service, and nowhere else: anyone who knows the address
# can browse public repositories with Tor Browser, nobody can sign up. Accounts are created only by the site admin (Site Administration
# -> User Accounts -> Create, or `forgejo admin user create` below).
#
# The first (admin) account has to come from the CLI, since there is no signup:
#   sudo -u forgejo forgejo --work-path /var/lib/forgejo \
#     --config /var/lib/forgejo/custom/conf/app.ini \
#     admin user create --admin --username desu --email <you> --random-password
# (it prints the generated password; change it at first login).
#
# The address is made by Tor on first start and is not in this (public) repository:
#   sudo cat /var/lib/tor/onion/forgejo/hostname
# The key next to it IS the address, so modules/backup.nix keeps that directory.
# Git over it: git -c http.proxy=socks5h://127.0.0.1:9050 clone http://ADDRESS/OWNER/REPO
# (the desktop is set up for it: a plain `git clone` works there).
#
# No Caddy, Cloudflare or certificate: Tor encrypts end to end and hands the
# requests to Forgejo on loopback. Git over SSH stays off.
let
  onionAddress = "/var/lib/tor/onion/forgejo/hostname";
  port = 3030;
  registryPort = 5000;
  mirrorEnvironment = {
    FORGEJO_API = "http://127.0.0.1:${toString port}/api/v1";
    # The owner that is a user account; the others are organizations.
    GITHUB_USER = "blockgameentity";
    MIRROR_OWNERS = lib.concatStringsSep " " [
      "blockgameentity"
      "desu-re"
      "ExamWatcher"
      "O-Blocken"
      "desu-renai"
      "desicebreak"
    ];
  };
in
{
  services.tor = {
    enable = true;
    # Only the onion service: no relay, no SOCKS port.
    relay.onionServices.forgejo = {
      version = 3;
      map = [
        {
          port = 80;
          target = {
            addr = "127.0.0.1";
            inherit port;
          };
        }
      ];
    };
  };
  # Forgejo needs its address to start; Tor writes it moments after its own first
  # start. Afterwards the file is there, and Forgejo does not depend on Tor running.
  systemd.services.forgejo-address = {
    description = "Wait for Forgejo's onion address";
    after = [ "tor.service" ];
    wants = [ "tor.service" ];
    requiredBy = [ "forgejo.service" ];
    before = [ "forgejo.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      TimeoutStartSec = 120;
    };
    script = "until [ -s ${onionAddress} ]; do sleep 1; done";
  };

  services.forgejo = {
    enable = true;
    secrets.server.DOMAIN = onionAddress;
    # SQLite: single-owner forge, and a plain file copy of /var/lib/forgejo
    # (with the unit stopped) is a complete backup; see modules/backup.nix.
    database.type = "sqlite3";
    lfs.enable = true;
    settings = {
      server = {
        # DOMAIN is filled in from onionAddress when Forgejo starts.
        ROOT_URL = "http://%(DOMAIN)s/";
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
        # Author address of commits made on the web, which github-sync also pushes to
        # GitHub: a fixed name, or it would be noreply.<the onion address>.
        NO_REPLY_ADDRESS = "noreply.git.desu.re";
      };
      openid = {
        ENABLE_OPENID_SIGNIN = false;
        ENABLE_OPENID_SIGNUP = false;
      };
      oauth2_client.ENABLE_AUTO_REGISTRATION = false;
      # Plain http inside Tor's own encryption, so a Secure cookie would be dropped.
      session.COOKIE_SECURE = false;
      # Tor passes no client address, so ignore whatever a visitor claims to be.
      security.REVERSE_PROXY_LIMIT = 0;
      mailer.ENABLED = false;
    };
  };

  # The module does not put the CLI on PATH; the bootstrap command above needs it.
  environment.systemPackages = [ config.services.forgejo.package ];

  # The container registry: TTML and SPAR live in the private organization
  # `registry` (scripts/publish-image.sh, made by `sudo hub-setup`). desu pulls from
  # this port on loopback, pushes come over the tailnet; nothing else of Forgejo is
  # served here. Forgejo sends clients to ROOT_URL for their login token, which
  # is the onion address, so that is rewritten to the address they came in on.
  services.forgejo.settings.packages.ENABLED = true;
  services.caddy.virtualHosts."http://:${toString registryPort}".extraConfig = ''
    @registry path /v2 /v2/*
    handle @registry {
      reverse_proxy 127.0.0.1:${toString port} {
        header_down WWW-Authenticate `realm="[^"]*/v2/token"` `realm="http://{http.request.hostport}/v2/token"`
      }
    }
    respond 404
  '';
  virtualisation.containers.registries.insecure = [ "127.0.0.1:${toString registryPort}" ];
  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ registryPort ];

  # Everything on GitHub is here too: services/forgejo/github-mirror.sh creates what
  # is missing once a day and keeps the visibility equal to GitHub's. Then
  # github-sync.sh (below) keeps both sides the same whichever one was pushed to;
  # archived repositories stay pull mirrors, fetched every 8 hours. The
  # owners are public names; the tokens live in /var/lib/secrets/github-mirror/
  # (root, 0700; see the script header for which files and scopes).
  systemd.services.github-mirror = {
    description = "Create Forgejo pull mirrors for every GitHub repository";
    after = [ "forgejo.service" "network-online.target" ];
    wants = [ "network-online.target" ];
    requires = [ "forgejo.service" ];
    environment = mirrorEnvironment;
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

  systemd.services.github-sync = {
    description = "Synchronise the repositories on GitHub and Forgejo both ways";
    after = [ "forgejo.service" "network-online.target" ];
    wants = [ "network-online.target" ];
    requires = [ "forgejo.service" ];
    environment = mirrorEnvironment;
    serviceConfig = {
      Type = "oneshot";
      ExecStart = lib.getExe (pkgs.writeShellApplication {
        name = "github-sync";
        runtimeInputs = with pkgs; [ coreutils curl git git-lfs jq ];
        text = builtins.readFile ../services/forgejo/github-sync.sh;
      });
      LoadCredential = [
        "github-mirror:/var/lib/secrets/github-mirror"
        "onion:${onionAddress}"
      ];
      DynamicUser = true;
      StateDirectory = "github-sync";
      StateDirectoryMode = "0700";
      UMask = "0077";
      TimeoutStartSec = "2h";
      Nice = 10;
      PrivateTmp = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      NoNewPrivileges = true;
    };
  };
  systemd.timers.github-sync = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "5min";
      OnUnitInactiveSec = "2min";
    };
  };
}
