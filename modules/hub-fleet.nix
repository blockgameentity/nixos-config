# What every NixOS machine does to be part of the fleet (docs/hub.md), and
# what desu does as its hub. Imported by modules/base.nix; everything talks
# over the tailnet only (ports from modules/hub-nodes.nix, opened on
# tailscale0 and nowhere else).
#
# Every machine:
#   - sends its journal to desu (`hub logs NODE` reads it there);
#   - watches its disks (smartd: self-tests and problems in the journal;
#     the smartctl exporter -> the disk health on status.desu.re);
#   - exports metrics for Prometheus on desu (node exporter);
#   - lets the user receive Taildrop files (`hub send`), as Tailscale operator;
#   - runs an sccache-dist build server where buildServer is set (`hub build`).
# desu: the journal collector, the sccache-dist scheduler, the atuin server,
# and the ports of hub serve (wake, clipboard).
{
  config,
  lib,
  pkgs,
  nixpkgs-unstable,
  ...
}:
let
  cfg = config.desu.hubFleet;
  fleet = import ./hub-nodes.nix;
  inherit (fleet) ports;
  desu = "desu.${fleet.tailnet}";
  isHub = config.networking.hostName == fleet.hub;
  # One sccache for clients, scheduler and servers alike: the dist protocol
  # must match, and desu is on the stable channel.
  sccacheBuild =
    (nixpkgs-unstable.legacyPackages.${pkgs.stdenv.hostPlatform.system}.sccache.override {
      distributed = true;
    }).overrideAttrs
      (old: {
        # Live CPUs: a build server offers the scheduler the CPUs in
        # $SCCACHE_DIST_CPUS_FILE (what `hub capacity` finds free on it, 0 for
        # none), read at every heartbeat (now every 10s), and the scheduler
        # takes the new count each time instead of only when a server joins.
        #
        # Local retry: a compile that fails on a build server is compiled again
        # locally instead of failing the build. Proc macros can read files the
        # client never sends (wayland-scanner's protocol XML) or run the client's
        # $CARGO (proc-macro-crate, in zbus), so a remote failure is not proof.
        #
        # Own loader: the client asked the `ldd` on PATH which libraries to pack
        # with a compiler. A nightly from a dev shell is linked to that flake's
        # glibc, `ldd` is the system's, so the package had the wrong libdl and
        # every remote rustc died with "libdl.so.2: cannot open shared object
        # file". It asks the compiler's own ld.so now (only the client changes).
        #
        # Local first: while fewer than $SCCACHE_LOCAL_SLOTS distributable
        # compiles run here, the next one stays here too (no packaging, no
        # network); only what does not fit goes to the scheduler. The machine
        # you build on is the fastest place for its own compiles, and a busy one
        # offers the others nothing, so without this a desktop build drained to
        # desu and the worker while its own threads waited. Also: a compiler
        # whose toolchain could not be packaged once (Nix's gcc/g++ wrappers
        # are shell scripts, so `ldd` finds no ELF) is compiled locally from
        # then on instead of failing to package on every C file. Client only.
        # Fleet client guard: a project dev shell that ships its own nixpkgs
        # sccache and exports `RUSTC_WRAPPER=sccache` overrides ~/.cargo/config.toml
        # and still reads ~/.config/sccache/config, sending unpatched jobs to
        # the scheduler where remote workers fail on `libc`'s `..` module paths
        # (and without local-retry that fails the build). The fleet client now
        # sends `X-Sccache-Fleet-Client: 1` on `alloc_job`; the scheduler rejects
        # any client without it using `AllocJobHttpResponse::Fail`, so unpatched
        # clients fall back cleanly to local compilation + local disk caching.
        patches = (old.patches or [ ]) ++ [
          ../patches/sccache-dist-proc-macro-files.patch
          ../patches/sccache-dist-live-cpus.patch
          ../patches/sccache-dist-local-retry.patch
          ../patches/sccache-dist-own-loader.patch
          ../patches/sccache-dist-local-first.patch
          ../patches/sccache-dist-fleet-client.patch
        ];
        # These assert what the patches change on purpose: a failed remote compile is
        # final (Local retry), and a compiler that failed to package is tried again
        # (Local first), and a client without the fleet's marker gets a server (Fleet
        # client: the scheduler refuses the test's plain request).
        checkFlags = (old.checkFlags or [ ]) ++ [
          "--skip=compiler::compiler::test::test_compiler_get_cached_or_compile_dist_failed_compile"
          "--skip=compiler::compiler::test::test_compiler_get_cached_or_compile_dist_error"
          "--skip=scheduler_daemon_waits_for_jwks_and_serves_authenticated_requests"
          # These want a root directory only root can write to; in the Nix sandbox / is
          # another user's. The build servers' own directories do pass this check.
          "--skip=private_cache_dir_tests"
        ];
        # Show every failing test file in one build, not just the first.
        cargoTestFlags = (old.cargoTestFlags or [ ]) ++ [ "--no-fail-fast" ];
      });

  # The client as cargo runs it. Its server listens on a socket named after
  # this very build, so no other sccache can stand in for it: a project dev
  # shell's own nixpkgs sccache started an unpatched server on the shared
  # default port (4226), and every patched client on the machine then compiled
  # through it, with none of the fixes above. An upgrade gets a fresh server
  # the same way, instead of talking to the previous build's until it idles
  # out. Local slots default to every thread (see "Local first").
  sccache = pkgs.symlinkJoin {
    name = "sccache-fleet-${sccacheBuild.version}";
    paths = [ sccacheBuild ];
    nativeBuildInputs = [ pkgs.makeWrapper ];
    inherit (sccacheBuild) version;
    postBuild = ''
      rm "$out/bin/sccache"
      makeWrapper ${sccacheBuild}/bin/sccache "$out/bin/sccache" \
        --run 'export SCCACHE_SERVER_UDS="''${SCCACHE_SERVER_UDS:-''${XDG_RUNTIME_DIR:-/tmp}/sccache-${builtins.substring 0 12 (baseNameOf "${sccacheBuild}")}.sock}"' \
        --run 'export SCCACHE_LOCAL_SLOTS="''${SCCACHE_LOCAL_SLOTS:-$(${pkgs.coreutils}/bin/nproc)}"'
    '';
  };

  # Cargo's jobs: this machine's threads (they fill first, "Local first"), plus
  # what the other builders may take, so there is overflow to send them. Capped
  # at this machine's threads again: when the others are busy the overflow
  # falls back to compiling here, at most twice the threads.
  me = fleet.nodes.${config.networking.hostName} or { };
  others = lib.filterAttrs (
    name: node: name != config.networking.hostName && (node.builds or false) && node ? threads
  ) fleet.nodes;
  othersThreads = lib.foldl' (
    sum: node: sum + builtins.floor ((node.ceiling or 1.0) * node.threads)
  ) 0 (lib.attrValues others);
  cargoJobs = if me ? threads then me.threads + lib.min me.threads othersThreads else null;

  # sccache-dist configs carry tokens: written at start from root-only files.
  serverToken = "/var/lib/secrets/sccache-dist-server.token";
  schedulerTokens = "/var/lib/secrets/sccache-dist.env";
in
{
  options.desu.hubFleet = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "This machine is part of the fleet (alerts, logs, metrics, disks).";
    };
    disks = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Watch the disks (smartd, the smartctl exporter). Off in VMs and WSL.";
    };
    buildServer = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Run an sccache-dist build server for `hub build` (its token comes
        with `hub join`). Its machine needs `builds = true` in
        modules/hub-nodes.nix to be woken for builds.
      '';
    };
    sccache = lib.mkOption {
      type = lib.types.package;
      default = sccache;
      readOnly = true;
      description = "The fleet's sccache (with sccache-dist); home/rust.nix uses it as cargo's wrapper.";
    };
    cargoJobs = lib.mkOption {
      type = lib.types.nullOr lib.types.int;
      default = cargoJobs;
      readOnly = true;
      description = "Cargo's `build.jobs` here: own threads plus overflow for the other builders (null: cargo's default).";
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        # Left over from the ntfy alerts (removed 2026-12-14); drop once deployed everywhere.
        systemd.tmpfiles.rules = [ "R /var/lib/hub-alerts" ];
        # --- logs: everything goes to desu as well (`hub logs`)
        services.journald.upload = lib.mkIf (!isHub) {
          enable = true;
          settings.Upload = {
            URL = "http://${desu}:${toString ports.journal}";
            # systemd-journal-remote decompresses every HTTP chunk it receives
            # as a whole blob, so a large compressed upload split over several
            # reads is dropped ("Empty reply from server"), failing this unit.
            Compression = "no";
          };
        };
        systemd.services.systemd-journal-upload.restartTriggers = lib.mkIf (!isHub) [
          config.environment.etc."systemd/journal-upload.conf".source
        ];
        # Wait for MagicDNS in the main process instead of failing: a switch
        # restarts tailscaled right before starting this, and a failed start
        # fails the switch. (Off the tailnet the 3 min watchdog restarts it.)
        systemd.services.systemd-journal-upload.serviceConfig.ExecStart = lib.mkIf (!isHub) [
          ""
          (pkgs.writeShellScript "journal-upload-wait-dns" ''
            until ${pkgs.getent}/bin/getent hosts ${desu} >/dev/null; do sleep 2; done
            exec ${config.systemd.package}/lib/systemd/systemd-journal-upload --save-state
          '')
        ];

        # --- metrics for Prometheus on desu (modules/monitoring.nix)
        services.prometheus.exporters.node = {
          enable = true;
          port = ports.nodeExporter;
          enabledCollectors = [ "systemd" ];
        };
        networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ ports.nodeExporter ];

        # --- hub send: Taildrop needs the user as Tailscale's operator
        services.tailscale.extraSetFlags = [ "--operator=${config.desu.primaryUser}" ];

        # --- SSH host keys: every node's, pinned (keys/hosts/NODE.pub), for
        # Tailscale SSH on 22 and the Nix builders' OpenSSH on 2222 (one key
        # per machine: Tailscale SSH serves /etc/ssh's host key where there is
        # one). ssh accepts a host when any known_hosts file has its key, so a
        # stale line in ~/.ssh/known_hosts (desu's from before Tailscale SSH)
        # no longer stops `hub join` with "REMOTE HOST IDENTIFICATION HAS
        # CHANGED". A node without a file here is left to accept-new.
        programs.ssh.knownHosts = lib.mapAttrs' (
          name: node:
          let
            host = lib.last (lib.splitString "@" node.ssh);
            fqdn = "${host}.${fleet.tailnet}";
          in
          lib.nameValuePair "fleet-${name}" {
            hostNames = lib.unique [
              name
              host
              fqdn
              "[${host}]:2222"
              "[${fqdn}]:2222"
            ];
            publicKeyFile = ../keys/hosts/${name}.pub;
          }
        ) (lib.filterAttrs (name: _: builtins.pathExists ../keys/hosts/${name}.pub) fleet.nodes);
      }

      # --- disks
      (lib.mkIf cfg.disks {
        services.smartd = {
          enable = true;
          autodetect = true;
          # Problems go to the journal (shipped to desu), not mail/wall/X11.
          notifications = {
            mail.enable = false;
            wall.enable = false;
            x11.enable = false;
          };
          # All attributes, offline tests, attribute autosave; short self-test
          # daily at 02, long one on Sundays at 04; temperature changes of 4 °C,
          # warn at 50, critical at 60. A sleeping disk is left asleep, but
          # checked anyway after 24 skipped checks (about 12 hours).
          defaults.autodetected = "-a -o on -S on -n standby,24,q -s (S/../.././02|L/../../7/04) -W 4,50,60";
        };
        # Every disk's SMART data for Prometheus on desu (status.desu.re). It
        # skips a disk in standby, so the spun-down HDDs stay asleep.
        services.prometheus.exporters.smartctl = {
          enable = true;
          port = ports.smartctl;
        };
        networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ ports.smartctl ];
      })

      # --- hub build: a build server on this machine
      (lib.mkIf cfg.buildServer {
        networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ ports.buildServer ];
        systemd.services.sccache-dist-server = {
          description = "sccache-dist build server (hub build)";
          wantedBy = [ "multi-user.target" ];
          after = [
            "network-online.target"
            "tailscaled.service"
            "hub-capacity.service"
          ];
          wants = [
            "network-online.target"
            "hub-capacity.service"
          ];
          unitConfig.ConditionPathExists = serverToken;
          # The CPUs it offers the scheduler: what `hub capacity` finds free
          # here, at every heartbeat (modules/hub-builder.nix). Without the
          # file, every CPU.
          environment.SCCACHE_DIST_CPUS_FILE = "/run/hub-capacity/sccache-cpus";
          path = [
            config.services.tailscale.package
            pkgs.coreutils
            pkgs.gawk
          ];
          # Runs as root: the overlay builder mounts and sandboxes (bubblewrap).
          serviceConfig = {
            LoadCredential = "token:${serverToken}";
            RuntimeDirectory = "sccache-dist-server";
            RuntimeDirectoryMode = "0700";
            CacheDirectory = "sccache-dist";
            Restart = "always";
            RestartSec = 30;
            # Lowest priority on the machine: a distributed compile (Desmonika's,
            # mostly) only gets CPU and disk nothing else wants, so Nix builds,
            # deploys, CI and services never wait on it.
            Nice = 19;
            CPUSchedulingPolicy = "idle";
            IOSchedulingClass = "idle";
            CPUWeight = 1;
            IOWeight = 1;
          };
          script = ''
            ip=""
            for _ in $(seq 60); do
              ip=$(tailscale ip -4 2>/dev/null | head -n1) && [ -n "$ip" ] && break
              sleep 2
            done
            [ -n "$ip" ] || { echo "no tailnet address" >&2; exit 1; }
            conf=$RUNTIME_DIRECTORY/server.toml
            cat > "$conf" <<EOF
            cache_dir = "$CACHE_DIRECTORY/toolchains"
            public_addr = "$ip:${toString ports.buildServer}"
            bind_address = "0.0.0.0:${toString ports.buildServer}"
            scheduler_url = "${fleet.services.build_scheduler}"
            [builder]
            type = "overlay"
            build_dir = "$CACHE_DIRECTORY/build"
            bwrap_path = "${pkgs.bubblewrap}/bin/bwrap"
            [scheduler_auth]
            type = "token"
            token = "$(cat "$CREDENTIALS_DIRECTORY/token")"
            EOF
            export SCCACHE_LOG=info
            exec ${sccache}/bin/sccache-dist server --config "$conf"
          '';
        };
      })

      # --- desu: the hub
      (lib.mkIf isHub {
        networking.firewall.interfaces.tailscale0.allowedTCPPorts = [
          ports.serve
          ports.journal
          ports.scheduler
          ports.atuin
        ];

        # Every other machine's journal, one file per machine.
        services.journald.remote = {
          enable = true;
          listen = "http";
          port = ports.journal;
          settings.Remote = {
            SplitMode = "host";
            MaxUse = "15G";
            Compression = "no"; # see services.journald.upload above
          };
        };
        systemd.services.systemd-journal-remote.restartTriggers = [
          config.environment.etc."systemd/journal-remote.conf".source
        ];
        # `hub logs NODE` reads them as desu.
        users.users.${config.desu.primaryUser}.extraGroups = [
          "systemd-journal"
          "systemd-journal-remote"
        ];

        # The build scheduler: hands each crate's compile to a free server.
        systemd.services.sccache-dist-scheduler = {
          description = "sccache-dist scheduler (hub build)";
          wantedBy = [ "multi-user.target" ];
          after = [ "network-online.target" ];
          wants = [ "network-online.target" ];
          unitConfig.ConditionPathExists = schedulerTokens;
          serviceConfig = {
            # `sccache-dist scheduler` daemonizes itself (the server does not).
            Type = "forking";
            DynamicUser = true;
            EnvironmentFile = schedulerTokens;
            RuntimeDirectory = "sccache-dist-scheduler";
            RuntimeDirectoryMode = "0700";
            Restart = "always";
            RestartSec = 10;
          };
          script = ''
            conf=$RUNTIME_DIRECTORY/scheduler.toml
            cat > "$conf" <<EOF
            public_addr = "0.0.0.0:${toString ports.scheduler}"
            [client_auth]
            type = "token"
            token = "$SCCACHE_CLIENT_TOKEN"
            [server_auth]
            type = "token"
            token = "$SCCACHE_SERVER_TOKEN"
            EOF
            export SCCACHE_LOG=info
            exec ${sccache}/bin/sccache-dist scheduler --config "$conf"
          '';
        };

        # The shared shell history (home/shared.nix syncs to it; `hub join`
        # logs each machine in). Tailnet only.
        services.atuin = {
          enable = true;
          host = "0.0.0.0";
          port = ports.atuin;
          openRegistration = true;
        };
      })
    ]
  );
}
