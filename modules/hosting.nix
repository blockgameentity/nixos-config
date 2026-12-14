# Private, single-user file/image hosting behind the existing Cloudflare edge.
# New storage, identity and transfer services are independently switchable and
# disabled by default; enabling one never supplies or prints its runtime secrets.
{
  config,
  lib,
  pkgs,
  nixpkgs-apps,
  ...
}:
let
  cfg = config.desu.hosting;
  appPkgs = nixpkgs-apps.legacyPackages.${pkgs.stdenv.hostPlatform.system};
  oidc = application: "https://auth.desu.re/application/o/${application}";
  envFileType = lib.types.strMatching "/var/lib/secrets/[^/]+";
  secretType = lib.mkOption {
    type = envFileType;
    description = "Root-only runtime environment file outside the Nix store.";
  };
  storageUnits =
    lib.optional cfg.zipline "zipline"
    ++ lib.optionals cfg.authentik [
      "podman-authentik-server"
      "podman-authentik-worker"
    ]
    ++ lib.optional cfg.nfs "nfs-server";
  # The Authentik image runs as UID/GID 1000 (its OCI config `User`), which
  # rootful Podman does not remap. Its bind mounts must be usable by that ID.
  authentikId = "1000";
  # Runtime copy of the root-only allowlist that the container user can read.
  # The directory, not the file, is mounted so a refreshed copy (new inode) is
  # seen without restarting the containers.
  authentikSecrets = "/run/authentik-secrets";
in
{
  options.desu.hosting = {
    storageRoot = lib.mkOption {
      type = lib.types.path;
      default = "/srv/storage";
    };
    requireStoragePool = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Refuse to run hosting services unless the encrypted data pool
        (desu.storage) is enabled. Set false only while storageRoot
        deliberately lives on the root filesystem, before the pool exists;
        the data is then as safe as the root disk.
      '';
    };
    # Mixed SSD/HDD RAID1 has no SSD-only placement guarantee. Keep the default
    # database on the root pool; an explicitly allocated SSD pool can override it.
    postgresqlRoot = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Optional explicit PostgreSQL dataDir; null preserves the stable channel's versioned cluster path.";
    };
    zipline = lib.mkEnableOption "Zipline image hosting";
    ziplineRoot = lib.mkOption {
      type = lib.types.path;
      default = "${config.desu.hosting.storageRoot}/zipline";
      description = ''
        Where Zipline keeps uploads and the chunks of uploads in progress (both
        on one filesystem, so finishing a chunked upload is a rename, not a
        copy). On desu this is the @zipline subvolume of the growable HDD pool
        (modules/bulk.nix). Zipline does not start while it is not mounted.
      '';
    };
    authentik = lib.mkEnableOption "Authentik identity provider";
    nfs = lib.mkEnableOption "private NFSv4.2 export";
    ziplineEnvironmentFile = secretType // {
      default = "/var/lib/secrets/zipline.env";
    };
    authentikEnvironmentFile = secretType // {
      default = "/var/lib/secrets/authentik.env";
    };
    discordAllowlistFile = lib.mkOption {
      type = envFileType;
      default = "/var/lib/secrets/discord-allowlist";
      description = "One immutable Discord user ID per line. Never a Nix/store value.";
    };
    authentikImage = lib.mkOption {
      type = lib.types.str;
      default = "ghcr.io/goauthentik/server@sha256:2621c13c611ef730d1c8bbc807bd4d7e2e786738347352f1c9cc05dcbd005398";
      description = "Authentik 2026.11.0 multi-architecture registry digest, verified with skopeo.";
    };
    nfsClients = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [
        "desktop.example.ts.net"
        "laptop.example.ts.net"
      ];
      description = "Explicit Tailscale client hostnames permitted by the export and tailnet ACL.";
    };
  };

  config = lib.mkMerge [
    {
      assertions = [
        {
          assertion =
            (cfg.zipline || cfg.authentik || cfg.nfs)
            -> (config.desu.storage.enable || !cfg.requireStoragePool);
          message = "Hosting and NFS require the encrypted storage pool to be explicitly enabled (or desu.hosting.requireStoragePool = false while storageRoot is on the root disk).";
        }
        {
          assertion = cfg.nfs -> cfg.nfsClients != [ ];
          message = "NFS requires explicit trusted Tailscale client hostnames.";
        }
      ];
      desu.storage.serviceUnits = storageUnits;
      services.postgresql.dataDir = lib.mkIf (cfg.postgresqlRoot != null) cfg.postgresqlRoot;
      desu.edge.proxies = lib.mkMerge [
        (lib.mkIf cfg.zipline { "i.desu.re".port = 3000; })
        (lib.mkIf cfg.authentik {
          "auth.desu.re" = {
            port = 9000;
            extraConfig = ''header Cache-Control "no-store"'';
          };
        })
      ];
    }
    (lib.mkIf cfg.zipline {
      services.zipline = {
        enable = true;
        package = appPkgs.zipline;
        database.createLocally = true;
        environmentFiles = [ cfg.ziplineEnvironmentFile ];
        settings = {
          CORE_HOSTNAME = "127.0.0.1";
          CORE_PORT = 3000;
          CORE_DEFAULT_DOMAIN = "i.desu.re";
          CORE_RETURN_HTTPS_URLS = "true";
          CORE_TRUST_PROXY = "true";
          CORE_TRUSTED_PROXIES = "127.0.0.1";
          DATASOURCE_TYPE = "local";
          DATASOURCE_LOCAL_DIRECTORY = "${cfg.ziplineRoot}/uploads";
          CORE_TEMP_DIRECTORY = "${cfg.ziplineRoot}/tmp";
          CHUNKS_ENABLED = "true";
          CHUNKS_SIZE = "64mb";
          CHUNKS_MAX = "95mb";
          # Bigger files arrive in CHUNKS_SIZE pieces (Cloudflare caps a request
          # body at 100 MB). Matches zipline_max in home/files/zipline-upload.sh.
          # Finishing a chunked upload briefly needs about twice the file's size
          # free on the pool (ziplineRoot), so this stays near half of it; raise
          # it as drives are added.
          FILES_MAX_FILE_SIZE = "500gb";
          FEATURES_USER_REGISTRATION = "false";
          FEATURES_OAUTH_REGISTRATION = "true";
          FEATURES_METRICS_ADMIN_ONLY = "true";
          INVITES_ENABLED = "false";
          OAUTH_BYPASS_LOCAL_LOGIN = "true";
          # Authentik serves these three for all providers, without the slug.
          OAUTH_OIDC_AUTHORIZE_URL = "https://auth.desu.re/application/o/authorize/";
          OAUTH_OIDC_USERINFO_URL = "https://auth.desu.re/application/o/userinfo/";
          OAUTH_OIDC_TOKEN_URL = "https://auth.desu.re/application/o/token/";
          OAUTH_OIDC_END_SESSION_URL = "${oidc "zipline"}/end-session/";
          OAUTH_OIDC_REDIRECT_URI = "https://i.desu.re/api/auth/oauth/oidc";
        };
      };
      # DynamicUser can only write its StateDirectory; explicitly own the pool path.
      users.users.zipline = {
        isSystemUser = true;
        group = "zipline";
      };
      users.groups.zipline = { };
      systemd.services.zipline.serviceConfig = {
        DynamicUser = lib.mkForce false;
        User = "zipline";
        Group = "zipline";
        # Private users cannot resolve the private container host's user IDs or
        # connect to the host PostgreSQL socket reliably across the namespace.
        PrivateUsers = lib.mkForce false;
        ReadWritePaths = [
          "${cfg.ziplineRoot}"
          "/var/lib/zipline"
        ];
      };
      # Never start on the bare mount point: without the pool, uploads would land
      # on the root disk and vanish behind the mount later. The directories are
      # made at start, on the mounted filesystem, not by tmpfiles at boot
      # (which can run before the pool is unlocked).
      systemd.services.zipline.unitConfig.RequiresMountsFor = [ cfg.ziplineRoot ];
      systemd.services.zipline.serviceConfig.ExecStartPre = lib.mkBefore [
        "+${pkgs.coreutils}/bin/install -d -o zipline -g zipline -m 0700 ${cfg.ziplineRoot} ${cfg.ziplineRoot}/uploads ${cfg.ziplineRoot}/tmp"
      ];
    })
    (lib.mkIf cfg.authentik {
      services.postgresql = {
        enable = true;
        ensureDatabases = [ "authentik" ];
        ensureUsers = [
          {
            name = "authentik";
            ensureDBOwnership = true;
          }
        ];
      };
      services.redis.servers.authentik = {
        enable = true;
        bind = "127.0.0.1";
        port = 6379;
        save = [ ];
      };
      virtualisation.oci-containers.containers = {
        authentik-server = {
          image = cfg.authentikImage;
          # The image entrypoint is `ak`; without a subcommand it prints help and exits.
          cmd = [ "server" ];
          volumes = [
            "${cfg.storageRoot}/authentik/media:/media"
            "${cfg.storageRoot}/authentik/custom-templates:/templates"
            "${cfg.storageRoot}/authentik/blueprints:/blueprints/custom"
            "${authentikSecrets}:/run/secrets:ro"
          ];
          environmentFiles = [ cfg.authentikEnvironmentFile ];
          environment = {
            AUTHENTIK_REDIS__HOST = "127.0.0.1";
            AUTHENTIK_POSTGRESQL__HOST = "127.0.0.1";
            # Required from 2026.11; it will not start without it.
            AUTHENTIK_WEB__BASE_URL = "https://auth.desu.re";
            AUTHENTIK_POSTGRESQL__NAME = "authentik";
            AUTHENTIK_POSTGRESQL__USER = "authentik";
            AUTHENTIK_POSTGRESQL__PORT = "5432";
            AUTHENTIK_LISTEN__HTTP = "127.0.0.1:9000";
            AUTHENTIK_LISTEN__HTTPS = "127.0.0.1:9443";
            AUTHENTIK_LISTEN__METRICS = "127.0.0.1:9300"; # default is *:9300
          };
          extraOptions = [
            "--network=host"
            "--add-host=host.containers.internal:127.0.0.1"
          ];
        };
        authentik-worker = {
          image = cfg.authentikImage;
          cmd = [ "worker" ];
          volumes = [
            "${cfg.storageRoot}/authentik/media:/media"
            "${cfg.storageRoot}/authentik/custom-templates:/templates"
            "${cfg.storageRoot}/authentik/certs:/certs"
            "${cfg.storageRoot}/authentik/blueprints:/blueprints/custom"
            "${authentikSecrets}:/run/secrets:ro"
            # Straight from the store: a change restarts the worker, which
            # applies blueprints on start (no secrets in it; they come via !Env).
            "${../services/authentik/discord-allowlist.yaml}:/blueprints/desu/discord-allowlist.yaml:ro"
            "${../services/authentik/apps.yaml}:/blueprints/desu/apps.yaml:ro"
          ];
          environmentFiles = [ cfg.authentikEnvironmentFile ];
          environment = {
            AUTHENTIK_REDIS__HOST = "127.0.0.1";
            AUTHENTIK_POSTGRESQL__HOST = "127.0.0.1";
            # Required from 2026.11; it will not start without it.
            AUTHENTIK_WEB__BASE_URL = "https://auth.desu.re";
            AUTHENTIK_POSTGRESQL__NAME = "authentik";
            AUTHENTIK_POSTGRESQL__USER = "authentik";
            AUTHENTIK_POSTGRESQL__PORT = "5432";
            # Host networking: the worker also runs a web listener (health) and
            # metrics, by default on *:9000 and *:9300, which took the server's
            # ports. Keep it on its own loopback ports.
            AUTHENTIK_LISTEN__HTTP = "127.0.0.1:9001";
            AUTHENTIK_LISTEN__HTTPS = "127.0.0.1:9444";
            AUTHENTIK_LISTEN__METRICS = "127.0.0.1:9301";
          };
          extraOptions = [
            "--network=host"
            "--add-host=host.containers.internal:127.0.0.1"
          ];
        };
      };
      # Refresh after editing the allowlist: sudo systemctl restart authentik-allowlist
      systemd.services.authentik-allowlist = {
        description = "Copy the Discord allowlist where Authentik's container user can read it";
        before = [
          "podman-authentik-server.service"
          "podman-authentik-worker.service"
        ];
        requiredBy = [
          "podman-authentik-server.service"
          "podman-authentik-worker.service"
        ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          UMask = "0077";
        };
        script = ''
          install -d -m 0500 -o ${authentikId} -g ${authentikId} ${authentikSecrets}
          install -m 0400 -o ${authentikId} -g ${authentikId} \
            ${cfg.discordAllowlistFile} ${authentikSecrets}/.discord-allowlist.new
          mv -f ${authentikSecrets}/.discord-allowlist.new ${authentikSecrets}/discord-allowlist
        '';
      };
      systemd.tmpfiles.rules = [
        # Old hand-applied copies; the worker now mounts the blueprint from the store.
        "r ${cfg.storageRoot}/authentik/discord-allowlist.yaml"
        "r ${cfg.storageRoot}/authentik/blueprints/discord-allowlist.yaml"
        "d ${cfg.storageRoot}/authentik 0700 root root -"
        "d ${cfg.storageRoot}/authentik/media 0700 ${authentikId} ${authentikId} -"
        "d ${cfg.storageRoot}/authentik/custom-templates 0700 ${authentikId} ${authentikId} -"
        "d ${cfg.storageRoot}/authentik/certs 0700 ${authentikId} ${authentikId} -"
        "d ${cfg.storageRoot}/authentik/blueprints 0700 ${authentikId} ${authentikId} -"
      ];
    })
    (lib.mkIf cfg.nfs {

      services.nfs.server = {
        enable = true;
        exports = ''
          ${cfg.storageRoot}/nfs ${
            lib.concatMapStringsSep " " (
              client: "${client}(rw,sync,root_squash,all_squash,anonuid=65534,anongid=65534,no_subtree_check)"
            ) cfg.nfsClients
          }
        '';
      };
      networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ 2049 ];
      systemd.tmpfiles.rules = [ "d ${cfg.storageRoot}/nfs 0700 nobody nogroup -" ];
    })
  ];
}
