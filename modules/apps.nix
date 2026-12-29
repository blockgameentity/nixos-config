{ config, lib, pkgs, ttml, ... }:
let
  cfg = config.desu;
  # Private images on our own Forgejo (the private organization `registry`, on
  # loopback: modules/forgejo.nix): published by scripts/publish-image.sh, pinned by digest.
  # The server pulls with a read:package-only token made by `sudo hub-setup`,
  # which never enters git or the store.
  registryLogin = {
    registry = "127.0.0.1:5000";
    username = "desu";
    passwordFile = "/var/lib/secrets/forgejo-registry-token";
  };
  # services/fluxer is vendored verbatim from the upstream self-hosting compose
  # bundle, so the file names are upstream's: docker-compose.yml is the stack and
  # docker-compose.proxy.yml is the overlay that puts it behind an existing
  # reverse proxy (modules/edge.nix terminates TLS and forwards here).
  compose =
    "${pkgs.docker-compose}/bin/docker-compose --project-name fluxer"
    + " --env-file /var/lib/secrets/fluxer.env"
    + " -f ${../services/fluxer}/docker-compose.yml"
    + " -f ${../services/fluxer}/docker-compose.proxy.yml";
in {
  options.desu.images = {
    overleaf = lib.mkOption { type = lib.types.str; description = "Existing Overleaf image, preferably pinned by digest"; };
    ttml = lib.mkOption { type = lib.types.str; description = "Built ttml-fixer image (runs as uid 10001) accessible to rootful Podman"; };
    spar = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Built spar-tilbuds-bot image; the service is disabled while null.";
    };
    mongo = lib.mkOption {
      type = lib.types.str;
      default = "mongo:8.0";
      description = ''
        Overleaf's MongoDB; 6.x needs 8.0. Move one major at a time and raise the
        featureCompatibilityVersion in between (docs/overleaf-upgrade.md).
      '';
    };
    redis = lib.mkOption {
      type = lib.types.str;
      default = "redis:7.4-alpine";
      description = "Overleaf's Redis (cache only; ioredis 4.x is compatible with 7.x).";
    };
  };
  options.desu.fluxer = {
    domain = lib.mkOption {
      type = lib.types.str;
      default = "chat.desu.re";
      description = ''
        Public hostname of the Fluxer instance. Non-secret, so it lives here (and
        is handed to Compose through the unit's environment) rather than in
        /var/lib/secrets/fluxer.env; modules/edge.nix serves the same name.
      '';
    };
    edgeBind = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1:42295";
      description = ''
        Loopback address the Fluxer edge container publishes: the port
        modules/edge.nix reverse-proxies chat.desu.re to. The container itself
        speaks plain HTTP on 8080 because TLS is terminated at the host Caddy.
      '';
    };
  };
  options.desu.ttmlCookies = lib.mkOption {
    type = lib.types.nullOr lib.types.path;
    default = null;
    description = "Optional Netscape cookie export; mounted read-only into the worker only.";
  };
  config = {
    # tmpfiles `d` lines also reset the owner/mode of an existing directory, on
    # every boot AND every switch, so each must name the user that writes there.
    systemd.tmpfiles.rules = lib.mkBefore [
      # The SPAR container runs as UID 10001, so root ownership here would
      # revoke access to its restored database and configuration on every boot.
      # The spar flake module also declares `d /srv/spar 0700 root root`; for a
      # duplicate path tmpfiles applies the FIRST line, so mkBefore makes this
      # one win (the other is logged as a duplicate and ignored).
      "d /srv/spar 0700 10001 10001 -"
      "d /srv/overleaf 0750 root root -"
      # Mounted as /var/lib/overleaf; the Overleaf services inside run as
      # www-data (33) and must traverse it (root:root 0750 => EACCES on
      # tmp/uploads and a permanent 502). The subdirectories are owned by 33.
      "d /srv/overleaf/data 0750 root 33 -"
      # mongo runs mongod as mongodb (999:999) and redis:*-alpine as redis
      # (999:1000). Their entrypoints chown the directory only at container
      # start, so a root-owned rule made every switch pull /data/db away from a
      # running mongod (fatal: "Permission denied" on its journal).
      "d /srv/overleaf/mongo 0700 999 999 -"
      "d /srv/overleaf/redis 0700 999 1000 -"
      "d /var/lib/secrets 0710 root caddy -"
    ];
    virtualisation.oci-containers = {
      backend = "podman";
      containers = {
        # Defined by the ttml and spar flake modules; only the registry login is added here.
        ttml-fixer-api.login = registryLogin;
        ttml-fixer-worker = {
          login = registryLogin;
          # The pinned image never renews the worker's lock and crashes every five
          # minutes. Drop this once desu.images.ttml is built from 2026-12-27 or later.
          volumes = [ "${ttml}/backend/src/ttml_fixer/worker.py:/app/backend/src/ttml_fixer/worker.py:ro" ];
        };
        overleaf-mongo = {
          image = cfg.images.mongo;
          cmd = [ "--replSet" "overleaf" ];
          volumes = [ "/srv/overleaf/mongo:/data/db" ];
          extraOptions = [ "--network=overleaf" "--network-alias=mongo" ];
        };
        overleaf-redis = {
          image = cfg.images.redis;
          volumes = [ "/srv/overleaf/redis:/data" ];
          extraOptions = [ "--network=overleaf" "--network-alias=redis" ];
        };
        overleaf = {
          image = cfg.images.overleaf;
          dependsOn = [ "overleaf-mongo" "overleaf-redis" ];
          ports = [ "127.0.0.1:1337:80" ];
          volumes = [ "/srv/overleaf/data:/var/lib/overleaf" ];
          extraOptions = [ "--network=overleaf" ];
          # OVERLEAF_INVITE_TOKEN_SECRET, made once by overleaf-secret.service.
          environmentFiles = [ "/var/lib/secrets/overleaf.env" ];
          environment = {
            OVERLEAF_APP_NAME = "Overleaf Community Edition";
            OVERLEAF_MONGO_URL = "mongodb://mongo/sharelatex?replicaSet=overleaf";
            OVERLEAF_REDIS_HOST = "redis";
            REDIS_HOST = "redis";
            OVERLEAF_SITE_URL = "https://overleaf.desu.re";
            OVERLEAF_BEHIND_PROXY = "true";
            OVERLEAF_SECURE_COOKIE = "true";
            ENABLED_LINKED_FILE_TYPES = "project_file,project_output_file";
            ENABLE_CONVERSIONS = "true";
            EMAIL_CONFIRMATION_DISABLED = "true";
          };
        };
      } // lib.optionalAttrs (cfg.images.spar != null) {
        spar-bot.login = registryLogin;
      };
    };
    # Container contract lives in the upstream flakes; only deployment inputs
    # (image, cookies) are set here.
    services.ttmlFixer = {
      enable = true;
      image = cfg.images.ttml;
      cookieFile = cfg.ttmlCookies;
      # Nothing secret is left for an env file (API tokens live in the token DB), so none is
      # required; set this to a file again if a secret setting is ever needed.
      environmentFile = null;
      # The old .env matched the repo defaults except this one, plus GPU-era runtime values
      # (device, torch.compile, batch sizes) that would override the homelab-cpu profile, so
      # it is deliberately NOT carried over. Public mode needs a token DB with an active token
      # and explicit HTTPS CORS origins (TTML_FIXER_CORS_ORIGINS, below).
      extraEnvironment = {
        TTML_FIXER_PUBLIC_INSTANCE = "true";
        TTML_FIXER_LYRICS_PROVIDERS = "true";
        # Browser origins allowed to call the API. Only the Spicy Lyrics (Spicetify) extension
        # runs in a browser context: it fetches from Spotify's own page. Limusic calls the API
        # from native Rust code (no CORS), so it needs only a bearer token. CORS is not access
        # control; per-client bearer tokens are what restrict use (docs/ttml-clients.md).
        TTML_FIXER_CORS_ORIGINS = "https://xpui.app.spotify.com";
      };
    };
    services.sparBot = lib.mkIf (cfg.images.spar != null) {
      enable = true;
      image = cfg.images.spar;
    };
    # Every Podman container (Overleaf, TTML, SPAR) starts on boot (oci-containers
    # autoStart wires each unit into multi-user.target) and is restarted whenever
    # it exits, not only on failure, forever: the default `on-failure` plus
    # systemd's start-rate limit would leave a container down after a crash loop
    # or a clean exit. A power cut simply means everything comes back at next boot.
    systemd.services = lib.mkMerge [ (lib.mapAttrs' (name: _: lib.nameValuePair "podman-${name}" {
      serviceConfig = {
        Restart = lib.mkForce "always";
        RestartSec = 5;
      };
      unitConfig.StartLimitIntervalSec = 0;
    }) config.virtualisation.oci-containers.containers) (lib.genAttrs [ "podman-overleaf-mongo" "podman-overleaf-redis" ] (_: {
      requires = [ "app-network.service" "overleaf-upgrade.service" ];
      after = [ "app-network.service" "overleaf-upgrade.service" ];
    }) // {
      app-network = {
        before = [ "podman-overleaf.service" "podman-overleaf-mongo.service" "podman-overleaf-redis.service" ];
        serviceConfig.Type = "oneshot";
        serviceConfig.RemainAfterExit = true;
        script = ''
          ${pkgs.podman}/bin/podman network exists overleaf || ${pkgs.podman}/bin/podman network create overleaf
        '';
      };
      # Makes the secret 6.2+ refuses to start without. It signs share and invite
      # links, so it is made once and kept (restic backs up /var/lib/secrets).
      overleaf-secret = {
        before = [ "podman-overleaf.service" ];
        unitConfig.ConditionPathExists = "!/var/lib/secrets/overleaf.env";
        serviceConfig = { Type = "oneshot"; UMask = "0077"; };
        script = ''
          secret=$(${pkgs.openssl}/bin/openssl rand -base64 32)
          echo "OVERLEAF_INVITE_TOKEN_SECRET=$secret" > /var/lib/secrets/overleaf.env.new
          mv /var/lib/secrets/overleaf.env.new /var/lib/secrets/overleaf.env
        '';
      };
      # Moves 5.5 data to 6.x once, before the containers start. On failure the
      # 5.5 data is put back and Overleaf stays down (docs/overleaf-upgrade.md).
      overleaf-upgrade = {
        requires = [ "app-network.service" ];
        after = [ "app-network.service" "network-online.target" ];
        wants = [ "network-online.target" ];
        unitConfig = {
          ConditionPathExists = "!/srv/overleaf/.upgraded-6";
          RequiresMountsFor = [ "/srv/overleaf" ];
        };
        restartIfChanged = false;
        path = [ pkgs.podman pkgs.gawk ];
        environment = {
          MONGO7 = "docker.io/library/mongo@sha256:2e7d41a1f44c2298ee549ab9be485f1e09fc80864b39d55b2a738d7bd8651208";
          MONGO8 = cfg.images.mongo;
          REDIS = cfg.images.redis;
          BRIDGE = "docker.io/sharelatex/sharelatex@sha256:15b96730c84a46ad160329e1923cb4632c89888ae4f59cd36d7d6cd29c50cf64"; # 5.5.7
          TARGET = cfg.images.overleaf;
        };
        serviceConfig = {
          Type = "oneshot";
          TimeoutStartSec = "2h";
          # Time to put the old data back when stopped halfway.
          TimeoutStopSec = "10min";
          KillMode = "mixed";
        };
        script = builtins.readFile ../scripts/overleaf-upgrade.sh;
      };
      podman-overleaf = {
        requires = [ "app-network.service" "overleaf-secret.service" "overleaf-upgrade.service" ];
        after = [ "app-network.service" "overleaf-secret.service" "overleaf-upgrade.service" ];
        preStart = ''
          ready=0
          for attempt in $(seq 1 90); do
            if ${pkgs.podman}/bin/podman exec overleaf-mongo mongosh --quiet --eval '
              try { rs.status() } catch (e) {
                if (e.code === 94) rs.initiate({_id:"overleaf",members:[{_id:0,host:"mongo:27017"}]});
                else throw e;
              }
              if (!db.hello().isWritablePrimary) quit(1);
            '; then ready=1; break; fi
            sleep 2
          done
          test "$ready" = 1
        '';
        serviceConfig.TimeoutStartSec = lib.mkForce 300;
      };
      # Compose retains Fluxer's health-gated dependencies and initialization job.
      # Always (re)started: wantedBy brings it up on every boot, including after a
      # power cut (no clean shutdown happened, so nothing is "stopped manually"),
      # and Restart retries `up -d` if it failed early (slow network, docker not
      # ready). Once up, Compose's own `restart: unless-stopped` covers crashes.
      fluxer = {
        wantedBy = [ "multi-user.target" ];
        requires = [ "docker.service" ];
        after = [ "docker.service" "network-online.target" ];
        wants = [ "network-online.target" ];
        restartTriggers = [
          ../services/fluxer/docker-compose.yml
          ../services/fluxer/docker-compose.proxy.yml
          ../services/fluxer/Caddyfile
        ];
        # Non-secret settings are declared here instead of in the secrets file, so
        # they are reviewed in git and cannot drift. Compose interpolation gives
        # the process environment precedence over --env-file, so a stale value in
        # fluxer.env is ignored rather than silently winning.
        environment = {
          # Compose refuses to run the bundle without this acknowledgement.
          FLUXER_SETTINGS_LOADED = "true";
          FLUXER_DOMAIN = cfg.fluxer.domain;
          FLUXER_PUBLIC_SCHEME = "https";
          FLUXER_PUBLIC_PORT = "443";
          # Read by the proxy overlay: publish plain HTTP on loopback only.
          FLUXER_EDGE_BIND = cfg.fluxer.edgeBind;
          # h3 needs UDP/443 published, which the host proxy does not do.
          FLUXER_EDGE_PROTOCOLS = "h1 h2";
        };
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          # Meilisearch migrates the search database on the first start of a new
          # release and the API waits on 21 health gates; 20 minutes covers a
          # restore-sized first start without masking a genuinely stuck stack.
          TimeoutStartSec = 1200;
          Restart = "on-failure";
          RestartSec = 30;
          ExecStart = "${compose} up -d --remove-orphans";
          ExecStop = "${compose} stop";
        };
      };
    }) ];
  };
}
