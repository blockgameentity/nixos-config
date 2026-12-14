# What every NixOS machine does to be part of the fleet (docs/hub.md), and
# what desu does as its hub. Imported by modules/base.nix; everything talks
# over the tailnet only (ports from modules/hub-nodes.nix, opened on
# tailscale0 and nowhere else).
#
# Every machine:
#   - reports failed system units to ntfy (topic `alerts`), at most once per
#     unit per half hour, with the unit's last log lines;
#   - sends its journal to desu (`hub logs NODE` reads it there);
#   - watches its disks (smartd: failing health, bad sectors, heat -> ntfy;
#     the smartctl exporter -> the disk health on status.desu.re);
#   - exports metrics for Prometheus on desu (node exporter);
#   - lets the user receive Taildrop files (`hub send`), as Tailscale operator;
#   - runs an sccache-dist build server where buildServer is set (`hub build`).
# desu: the journal collector, the sccache-dist scheduler, the atuin server,
# and the ports of hub serve (wake, clipboard, alerts -> ntfy).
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
  notifyUrl = fleet.services.notify;
  # One sccache for clients, scheduler and servers alike: the dist protocol
  # must match, and desu is on the stable channel.
  sccache =
    (nixpkgs-unstable.legacyPackages.${pkgs.stdenv.hostPlatform.system}.sccache.override {
      distributed = true;
    }).overrideAttrs
      (old: {
        # Distributed compiles failed for crates whose `#[path]` walks through a
        # directory none of their inputs is in (libc: `nptl/bits/../../x86/...`):
        # the client now sends those directories too (only the client changes).
        patches = (old.patches or [ ]) ++ [ ../patches/sccache-dist-traversed-dirs.patch ];
      });

  # OnFailure= of every system service: post the unit and its last log lines.
  alert = pkgs.writeShellApplication {
    name = "hub-alert";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.curl
      pkgs.jq
      config.systemd.package
    ];
    text = ''
      unit=$1
      state=/var/lib/hub-alerts
      now=$(date +%s)
      last=$(cat "$state/$unit" 2>/dev/null || echo 0)
      # A unit that keeps failing is reported once per half hour.
      if (( now - last < 1800 )); then exit 0; fi
      echo "$now" > "$state/$unit"
      logs=$(journalctl --unit="$unit" --lines=15 --output=cat --no-pager 2>/dev/null | tail -c 2500)
      jq -n --arg host "${config.networking.hostName}" --arg unit "$unit" --arg logs "$logs" '{
        topic: "alerts",
        title: "\($host): \($unit) failed",
        message: (if $logs == "" then "(no log lines)" else $logs end),
        priority: 4,
        tags: ["rotating_light", $host]
      }' | curl -fsS --max-time 20 -H 'Content-Type: application/json' --data-binary @- ${notifyUrl} >/dev/null
    '';
  };
  alertUnits = pkgs.runCommand "hub-alert-units" { } ''
    mkdir -p $out/etc/systemd/system/service.d $out/etc/systemd/system/hub-alert@.service.d
    # Every service...
    cat > $out/etc/systemd/system/service.d/10-hub-alert.conf <<'EOF'
    [Unit]
    OnFailure=hub-alert@%n.service
    EOF
    # ...except the alert itself (drop-ins apply in name order: this one last).
    cat > $out/etc/systemd/system/hub-alert@.service.d/99-no-alert.conf <<'EOF'
    [Unit]
    OnFailure=
    EOF
  '';

  # smartd's -M exec hook: SMARTD_* describe what it found.
  smartdAlert = pkgs.writeShellScript "smartd-ntfy" ''
    ${pkgs.jq}/bin/jq -n --arg host "${config.networking.hostName}" \
      --arg dev "''${SMARTD_DEVICESTRING:-$SMARTD_DEVICE}" --arg type "''${SMARTD_FAILTYPE:-?}" \
      --arg msg "''${SMARTD_FULLMESSAGE:-$SMARTD_MESSAGE}" '{
        topic: "alerts",
        title: "\($host): disk \($dev): \($type)",
        message: $msg,
        priority: 5,
        tags: ["floppy_disk", $host]
      }' | ${pkgs.curl}/bin/curl -fsS --max-time 20 -H 'Content-Type: application/json' \
      --data-binary @- ${notifyUrl} >/dev/null
  '';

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
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        # --- failure alerts
        systemd.packages = [ alertUnits ];
        systemd.services."hub-alert@" = {
          description = "Report %i's failure to ntfy";
          serviceConfig = {
            Type = "oneshot";
            ExecStart = "${lib.getExe alert} %i";
            StateDirectory = "hub-alerts";
          };
        };

        # --- logs: everything goes to desu as well (`hub logs`)
        services.journald.upload = lib.mkIf (!isHub) {
          enable = true;
          settings.Upload.URL = "http://${desu}:${toString ports.journal}";
        };

        # --- metrics for Prometheus on desu (modules/monitoring.nix)
        services.prometheus.exporters.node = {
          enable = true;
          port = ports.nodeExporter;
          enabledCollectors = [ "systemd" ];
        };
        networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ ports.nodeExporter ];

        # --- hub send: Taildrop needs the user as Tailscale's operator
        services.tailscale.extraSetFlags = [ "--operator=${config.desu.primaryUser}" ];
      }

      # --- disks
      (lib.mkIf cfg.disks {
        services.smartd = {
          enable = true;
          autodetect = true;
          # Our own notification (ntfy) instead of mail/wall/X11.
          notifications = {
            mail.enable = false;
            wall.enable = false;
            x11.enable = false;
          };
          # All attributes, offline tests, attribute autosave; short self-test
          # daily at 02, long one on Sundays at 04; temperature changes of 4 °C,
          # warn at 50, critical at 60. A sleeping disk is left asleep, but
          # checked anyway after 24 skipped checks (about 12 hours).
          defaults.autodetected = "-a -o on -S on -n standby,24,q -s (S/../.././02|L/../../7/04) -W 4,50,60 -m <nomailer> -M exec ${smartdAlert}";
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
          ];
          wants = [ "network-online.target" ];
          unitConfig.ConditionPathExists = serverToken;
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
            # Lowest priority on the machine: a distributed compile (mutq's,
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
          };
        };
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
