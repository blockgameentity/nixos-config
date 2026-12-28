# nix.desu.re: the binary cache (Attic) on desu.
#
# Two caches on one server, both stored on NVMe:
#   desu          public, read through Cloudflare at https://nix.desu.re/desu:
#                 github.com/blockgameentity/pkgs, rebuilt every night here
#                 (nix-cache-fill) and pushed;
#   workstations  private, shared over Tailscale by all four Linux machines.
#                 Includes project dependencies and shells built on worker.
# Uploads never go through Cloudflare (100 MB request cap): the server's own
# port is open on tailscale0 only. Paths cache.nixos.org already has are not
# stored again.
#
# The front page (https://nix.desu.re/) lists the packages and how to use the
# cache; it is generated from the desu-pkgs input.
#
# One-time setup, as root (scripts/nix-cache-setup.sh): the chunk directory,
# the server's token-signing secret (/var/lib/secrets/atticd.env), the two
# caches and the push tokens. The public keys it prints go into
# modules/nix-cache-keys.nix.
{
  config,
  lib,
  pkgs,
  desu-pkgs,
  ...
}:
let
  cfg = config.desu.nixCache;
  port = cfg.port;
  local = "http://127.0.0.1:${toString port}";
  fillToken = "/var/lib/secrets/attic-fill.token";

  # The front page: every package with its version and description.
  pkgList =
    let
      linux = desu-pkgs.packages.x86_64-linux;
      darwin = desu-pkgs.packages.aarch64-darwin;
    in
    lib.mapAttrsToList (name: p: {
      inherit name;
      version = p.version or "";
      description = p.meta.description or "";
      homepage = p.meta.homepage or "";
      systems = [ "x86_64-linux" ] ++ lib.optional (darwin ? ${name}) "aarch64-darwin";
    }) linux;
  esc = lib.escapeXML;
  keyLine =
    if cfg.publicKeys ? desu then
      "extra-trusted-public-keys = ${cfg.publicKeys.desu}"
    else
      "extra-trusted-public-keys = (being set up)";
  row = p: ''
    <tr>
      <td><a href="${esc (if p.homepage != "" then p.homepage else "https://github.com/blockgameentity/pkgs")}">${esc p.name}</a></td>
      <td class="v">${esc p.version}</td>
      <td>${esc p.description}</td>
      <td class="v">${esc (lib.concatStringsSep " " p.systems)}</td>
    </tr>'';
  # The privacy page Google's OAuth consent screen links to (the desu-bulk
  # project: rclone's access to my own Google Drive, modules/bulk-cloud.nix).
  privacy = pkgs.writeTextDir "privacy.html" ''
    <!DOCTYPE html>
    <html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
    <title>Privacy - desu.re</title>
    <style>body{margin:0;background:#0d0b0e;color:#e8e2e6;font:15px/1.6 Inter,system-ui,sans-serif}main{max-width:40rem;margin:0 auto;padding:4rem 1.5rem}h1 span{color:#ff4d6d}p{color:#8b8189}</style>
    </head><body><main>
    <h1>Privacy<span>.</span></h1>
    <p>desu-bulk is a personal tool, not a public service. It signs in only to its owner's own
    Google accounts and uses Google Drive as encrypted storage for the owner's files: everything
    is encrypted on the owner's server before upload. No data from anyone else is collected,
    and nothing is shared with, sold to or shown to third parties.</p>
    <p>Contact: the owner of desu.re.</p>
    </main></body></html>
  '';
  site = pkgs.writeTextDir "index.html" ''
    <!DOCTYPE html>
    <html lang="en">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>nix.desu.re</title>
    <style>
      :root { color-scheme: dark; --bg: #0d0b0e; --fg: #e8e2e6; --muted: #8b8189; --line: #2a2429; --accent: #ff4d6d; }
      * { box-sizing: border-box; }
      body { margin: 0; background: var(--bg); color: var(--fg); font: 15px/1.6 Inter, system-ui, sans-serif; }
      main { max-width: 56rem; margin: 0 auto; padding: 4rem 1.5rem; }
      h1 { font-size: 2rem; margin: 0 0 .25rem; letter-spacing: -.01em; }
      h1 span { color: var(--accent); }
      h2 { font-size: 1rem; text-transform: uppercase; letter-spacing: .08em; color: var(--muted); margin: 3rem 0 1rem; }
      p { color: var(--muted); margin: 0 0 1rem; }
      a { color: var(--fg); text-decoration-color: var(--accent); text-underline-offset: 3px; }
      table { width: 100%; border-collapse: collapse; }
      td { padding: .6rem .75rem .6rem 0; border-top: 1px solid var(--line); vertical-align: top; }
      td:first-child { font-weight: 600; white-space: nowrap; }
      td.v { color: var(--muted); font: 13px/1.6 "JetBrains Mono", ui-monospace, monospace; white-space: nowrap; }
      pre { background: #151216; border: 1px solid var(--line); border-left: 3px solid var(--accent); padding: 1rem; overflow-x: auto; font: 13px/1.6 "JetBrains Mono", ui-monospace, monospace; margin: 0 0 1rem; }
      @media (max-width: 40rem) { td.v:last-child { display: none; } }
    </style>
    </head>
    <body>
    <main>
      <h1>nix<span>.</span>desu.re</h1>
      <p>Software I use and maintain outside nixpkgs, as a flake, with a binary cache.
         Source: <a href="https://github.com/blockgameentity/pkgs">github.com/blockgameentity/pkgs</a>.</p>

      <h2>Packages</h2>
      <table>
    ${lib.concatMapStrings row pkgList}
      </table>

      <h2>Use</h2>
      <pre>nix run github:blockgameentity/pkgs#limusic</pre>
      <p>The cache, for <code>nix.conf</code> (or <code>nix.settings</code> on NixOS):</p>
      <pre>extra-substituters = https://nix.desu.re/desu
    ${esc keyLine}</pre>
      <p>As an overlay: <code>nixpkgs.overlays = [ inputs.desu-pkgs.overlays.default ];</code>, then
         <code>pkgs.desu.&lt;name&gt;</code>. The cache holds the builds against the flake's own lock,
         refilled every night.</p>
    </main>
    </body>
    </html>
  '';
in
{

  options.desu.nixCache = {
    enable = lib.mkEnableOption "the Attic binary cache at nix.desu.re";
    port = lib.mkOption {
      type = lib.types.port;
      default = 8099;
      description = "Attic's own port (on localhost and tailscale0).";
    };
    host = lib.mkOption {
      type = lib.types.str;
      default = "nix.desu.re";
    };
    tailnetHost = lib.mkOption {
      type = lib.types.str;
      default = "desu.taile365fb.ts.net";
      description = "desu's tailnet name: the API (uploads) is advertised there.";
    };
    storage = lib.mkOption {
      type = lib.types.str;
      default = "/srv/attic-nvme";
      description = "Where Attic keeps the chunks.";
    };
    publicKeys = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = import ./nix-cache-keys.nix;
      description = "The caches' public keys (`attic cache info`), shown on the front page.";
    };
  };

  config = lib.mkIf cfg.enable {
    users.users.atticd = {
      isSystemUser = true;
      group = "atticd";
    };
    users.groups.atticd = { };

    services.atticd = {
      enable = true;
      # ATTIC_SERVER_TOKEN_RS256_SECRET_BASE64, made by scripts/nix-cache-setup.sh.
      environmentFile = "/var/lib/secrets/atticd.env";
      settings = {
        listen = "[::]:${toString port}";
        # Clients push to whatever the server names as its API, so that is the
        # tailnet name: uploads through Cloudflare fail past its 100 MB cap
        # (HTTP 413). Downloads are advertised at nix.desu.re.
        api-endpoint = "http://${cfg.tailnetHost}:${toString port}/";
        substituter-endpoint = "https://${cfg.host}/";
        storage = {
          type = "local";
          path = cfg.storage;
        };
        compression.type = "zstd";
        # PostgreSQL, not SQLite: with both workstations uploading and parallel
        # downloads, SQLite's single writer ran the connection pool dry and
        # cut NAR downloads short ("NAR ... is incomplete" on the clients).
        database.url = "postgresql://atticd@localhost/atticd?host=/run/postgresql";
        garbage-collection = {
          interval = "12 hours";
          # Per cache: `attic cache configure workstations --retention-period ...`.
          default-retention-period = "6 months";
        };
      };
    };
    # Never write chunks to the root filesystem under an unmounted /srv.
    systemd.services.atticd.unitConfig.RequiresMountsFor = [ cfg.storage ];
    # Peer authentication on the host's PostgreSQL socket needs the real user,
    # as Zipline's does (modules/hosting.nix).
    systemd.services.atticd.serviceConfig.PrivateUsers = lib.mkForce false;
    services.postgresql = {
      enable = true;
      ensureDatabases = [ "atticd" ];
      ensureUsers = [
        {
          name = "atticd";
          ensureDBOwnership = true;
        }
      ];
    };

    # Pushes and the workstations' reads come straight in over the tailnet.
    networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ port ];

    desu.edge.proxies.${cfg.host} = {
      inherit port;
      # The front page; everything else is Attic. Inside the handle, the
      # Cloudflare-only check runs again: `handle` sorts before `respond`.
      extraConfig = ''
        @privacy path /privacy
        handle @privacy {
          respond @notCloudflare 403
          root * ${privacy}
          rewrite * /privacy.html
          file_server
        }
        @home path / /index.html
        handle @home {
          respond @notCloudflare 403
          root * ${site}
          rewrite * /index.html
          header Cache-Control "public, max-age=300"
          file_server
        }
      '';
    };

    # Every night: build blockgameentity/pkgs (main) and push it to `desu`.
    systemd.services.nix-cache-fill = {
      description = "Build github:blockgameentity/pkgs and push it to the public cache";
      after = [
        "atticd.service"
        "network-online.target"
      ];
      wants = [ "network-online.target" ];
      path = [
        config.nix.package
        pkgs.attic-client
        pkgs.jq
        pkgs.curl
      ];
      unitConfig.ConditionPathExists = fillToken;
      serviceConfig = {
        Type = "oneshot";
        DynamicUser = true;
        LoadCredential = "token:${fillToken}";
        CacheDirectory = "nix-cache-fill";
        RuntimeDirectory = "nix-cache-fill";
        RuntimeDirectoryMode = "0700";
        Nice = 19;
        IOSchedulingClass = "idle";
        TimeoutStartSec = "8h";
      };
      script = ''
        export HOME=$CACHE_DIRECTORY XDG_CONFIG_HOME=$RUNTIME_DIRECTORY
        attic login --set-default local ${local} "$(cat "$CREDENTIALS_DIRECTORY/token")" >/dev/null
        flake=github:blockgameentity/pkgs
        failed=""
        for name in $(nix eval --refresh --json "$flake#packages.x86_64-linux" --apply builtins.attrNames | jq -r '.[]'); do
          echo "== $name"
          if out=$(nix build --no-link --print-out-paths "$flake#packages.x86_64-linux.$name"); then
            attic push local:desu $out || failed="$failed $name(push)"
          else
            failed="$failed $name"
          fi
        done
        # Bloody's Blood starter exists only in this cache, which drops what nobody
        # downloads for six months: download it.
        stage0=$(nix eval --raw "$flake#packages.x86_64-linux.bloody.blood.stage0File")
        hash=$(basename "$stage0" | cut -c1-32)
        nar=$(curl -fsS "${local}/desu/$hash.narinfo" | sed -n "s/^URL: //p")
        curl -fsS -o /dev/null "${local}/desu/$nar" || failed="$failed blood-stage0"
        if [ -n "$failed" ]; then
          echo "failed:$failed"
          exit 1
        fi
      '';
    };
    systemd.timers.nix-cache-fill = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "*-*-* 03:30";
        RandomizedDelaySec = "30m";
        Persistent = true;
      };
    };

    # One-time setup, as root, after the first switch: `sudo nix-cache-setup`.
    environment.systemPackages = [
      # One-time, as root, after the switch to PostgreSQL:
      # `sudo attic-sqlite-to-postgres` copies the old SQLite database's rows
      # into the schema atticd made at its first start, then keeps the SQLite
      # file as server.db.migrated. Does nothing once that's done.
      (pkgs.writeShellApplication {
        name = "attic-sqlite-to-postgres";
        runtimeInputs = [
          pkgs.pgloader
          pkgs.sqlite
          pkgs.util-linux
          pkgs.coreutils
          config.systemd.package
          config.services.postgresql.package
        ];
        text = ''
          [ "$(id -u)" = 0 ] || { echo "run it with sudo" >&2; exit 1; }
          db=/var/lib/private/atticd/server.db
          [ -f "$db" ] || { echo "no SQLite database at $db: nothing to migrate"; exit 0; }
          migrations=$(runuser -u postgres -- psql -d atticd -tAc "select count(*) from seaql_migrations" 2>/dev/null || echo 0)
          [ "$migrations" -gt 0 ] || { echo "atticd hasn't made its PostgreSQL schema yet: start atticd once first" >&2; exit 1; }
          work=$(mktemp -d)
          trap 'rm -rf "$work"; systemctl start atticd.service' EXIT
          systemctl stop atticd.service
          sqlite3 -readonly "$db" ".backup $work/server.db"
          chown -R postgres "$work"
          cat > "$work/load" <<EOF
          LOAD DATABASE
            FROM sqlite://$work/server.db
            INTO postgresql://postgres@unix:/run/postgresql:5432/atticd
          WITH data only, truncate, disable triggers, reset sequences,
               workers = 4, concurrency = 1, batch rows = 20000, prefetch rows = 20000
          EXCLUDING TABLE NAMES LIKE 'seaql_migrations', 'sqlite_sequence';
          EOF
          runuser -u postgres -- pgloader "$work/load"
          for t in cache nar chunk chunkref object; do
            echo "$t: sqlite $(sqlite3 -readonly "$db" "select count(*) from $t"), postgresql $(runuser -u postgres -- psql -d atticd -tAc "select count(*) from $t")"
          done
          mv "$db" "$db.migrated"
          rm -f "$db-wal" "$db-shm"
          echo "done; the old database is kept as $db.migrated"
        '';
      })
      (pkgs.writeShellApplication {
        name = "nix-cache-setup";
        runtimeInputs = [
          pkgs.openssl
          pkgs.gnused
          pkgs.btrfs-progs
          pkgs.attic-client
          pkgs.coreutils
          pkgs.util-linux
          pkgs.curl
          config.systemd.package
          config.services.atticd.package
        ];
        text = ''
          [ "$(id -u)" = 0 ] || { echo "run it with sudo" >&2; exit 1; }
          # Existing servers must finish copying the chunks before setup.
          if [ -e /var/lib/secrets/atticd.env ] && [ ! -d ${cfg.storage} ]; then
            systemctl start attic-storage.service
          fi
          install -d -m0750 -o atticd -g atticd ${cfg.storage}
          # 2. The server's token-signing key.
          env=${config.services.atticd.environmentFile}
          if [ ! -s "$env" ]; then
            umask 077
            echo "ATTIC_SERVER_TOKEN_RS256_SECRET_BASE64=\"$(openssl genrsa -traditional 4096 2>/dev/null | base64 -w0)\"" > "$env"
            echo "created $env"
          fi
          # Read the active server configuration when minting client tokens.
          systemctl restart atticd.service
          for _ in $(seq 30); do curl -fsS -o /dev/null ${local}/ 2>/dev/null && break; sleep 1; done
          # 3. Tokens (made only once each) and the two caches.
          # shellcheck disable=SC1090
          source "$env"
          export ATTIC_SERVER_TOKEN_RS256_SECRET_BASE64
          atticConfig=$(systemctl show -p ExecStart --value atticd | sed -n 's|.* -f \([^ ]*\) .*|\1|p')
          test -f "$atticConfig"
          admin=/var/lib/secrets/attic-admin.token
          mk() { # file sub args...
            local f=$1 sub=$2; shift 2
            [ -s "$f" ] && return
            (umask 077; atticadm -f "$atticConfig" make-token --sub "$sub" --validity 10y "$@" > "$f")
            echo "made token $sub"
          }
          mk "$admin" admin --pull '*' --push '*' --delete '*' --create-cache '*' \
            --configure-cache '*' --configure-cache-retention '*' --destroy-cache '*'
          mk ${fillToken} nix-cache-fill --pull desu --push desu
          mk /var/lib/secrets/attic-push.token desu-host --pull workstations --push workstations --pull desu
          (umask 077; printf "machine %s password %s\n" "${cfg.tailnetHost}" "$(cat /var/lib/secrets/attic-push.token)" > /var/lib/secrets/attic-netrc)
          # Collected by `hub join` on each workstation (modules/hub-setup.nix).
          hand=/home/${config.desu.primaryUser}/hub-handoff
          for host in desktop laptop worker; do
            install -d -m 0700 -o ${config.desu.primaryUser} -g users "$hand" "$hand/$host"
            mk "$hand/$host/attic.token" "$host" --pull workstations --push workstations --pull desu
            chown ${config.desu.primaryUser}:users "$hand/$host/attic.token"
          done
          export HOME; HOME=$(mktemp -d); trap 'rm -rf "$HOME"' EXIT
          attic login --set-default local ${local} "$(cat "$admin")" >/dev/null
          attic cache info local:desu >/dev/null 2>&1 || { attic cache create local:desu --public; echo "created cache desu (public)"; }
          attic cache info local:workstations >/dev/null 2>&1 || {
            attic cache create local:workstations
            attic cache configure local:workstations --retention-period '3 months'
            echo "created cache workstations (private, 3 months)"
          }
          echo
          echo "public keys:"
          for c in desu workstations; do attic cache info local:$c 2>&1 | grep 'Public Key' || true; done
          echo "workstation tokens: $hand/{desktop,laptop,worker}/attic.token (run 'hub join' there)"
        '';
      })
    ];
  };
}
