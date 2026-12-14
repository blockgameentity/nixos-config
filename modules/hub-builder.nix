# Nix builds spread over the machines, by what each can give right now
# (docs/hub.md, "One build over every machine").
#
# Builders: the nodes with `nix_builder` in modules/hub-nodes.nix (desu, the
# worker, the desktop). Nix's remote builds run as root (nix-daemon), which
# Tailscale SSH's browser check cannot serve, so each builder answers them with
# its own OpenSSH on port 2222, tailnet only, for one key and one forced
# command (nix.sshServe: the store protocol, nothing else). The private key is
# handed out by `hub join` (/var/lib/secrets/hub-builder.key); keys/hub-builder.pub
# is its public half.
#
# Capacity: every fleet machine runs `hub capacity daemon`. It measures the
# CPU threads it has free for builds below its ceiling, reports them to hub
# serve on desu, offers the sccache-dist scheduler its share (hub-fleet.nix),
# and keeps /run/hub-capacity/nix-machines, the builders file, current from
# every machine's report: a builder gets one job slot per 4 free threads and a
# speed factor of free threads × its speed, so Nix spreads the work in
# proportion to what each can give; one that is busy drops out until it has
# room again. Nix builds come first: idle-priority work (sccache-dist compiles,
# queue jobs) counts as free for them.
#
# A builder with a ceiling below 1 (desu: 0.8) runs the Nix daemon and the
# sccache-dist server in hub-builds.slice, whose CPU quota holds both to that
# share of the machine.
#
# Sleeping builders (the worker) are listed only where `wakeSleepers` is on
# (the laptop): Nix's connection wakes them through hub serve first.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.desu.hubBuilder;
  fleet = import ./hub-nodes.nix;
  me = config.networking.hostName;
  meNode = fleet.nodes.${me} or null;
  inFleet = meNode != null;
  isBuilder = inFleet && (meNode.nix_builder or false);
  builders = lib.filterAttrs (name: node: (node.nix_builder or false) && name != me) fleet.nodes;
  # The tailnet name: the host part of its SSH destination (desktop-1).
  tailHost = node: lib.last (lib.splitString "@" node.ssh);
  port = 2222;
  key = "/var/lib/secrets/hub-builder.key";
  dir = "/run/hub-capacity";

  # desu's 80%: a quota on everything the fleet's builds run in.
  ceiling = if inFleet then meNode.ceiling or 1.0 else 1.0;
  quota =
    if isBuilder && ceiling < 1.0 && meNode ? threads then
      "${toString (builtins.floor (ceiling * meNode.threads * 100 + 0.5))}%"
    else
      null;
  buildSlice = if quota != null then "hub-builds.slice" else "system.slice";
  buildServer = config.desu.hubFleet.buildServer;

  # hub's view of the fleet, for the daemon (home/hub.nix writes the user's).
  hubConfig = pkgs.writeText "hub-capacity.json" (
    builtins.toJSON {
      inherit (fleet) hub nodes services;
      self = me;
    }
  );

  wake =
    name:
    pkgs.writeShellScript "hub-wake-${name}" ''
      ${pkgs.curl}/bin/curl -fsS -o /dev/null --max-time 200 -X POST \
        '${fleet.services.serve}/wake/${name}?timeout=180' >&2 || true
    '';
  sshEntry =
    name: node:
    ''
      Host hub-${name}
        HostName ${tailHost node}.${fleet.tailnet}
        Port ${toString port}
        User nix-ssh
        IdentityFile ${key}
        IdentitiesOnly yes
        StrictHostKeyChecking accept-new
    ''
    + (
      if node.sleeps or false then
        "  ConnectTimeout 240\n"
        + "  ProxyCommand ${pkgs.bash}/bin/bash -c '${wake name}; exec ${pkgs.netcat-openbsd}/bin/nc %h %p'\n"
      else
        "  ConnectTimeout 10\n"
    );
in
{
  imports = [
    (lib.mkRemovedOptionModule [ "desu" "hubBuilder" "useWorker" ]
      "Nix builds now go to every builder by its free capacity (desu.hubBuilder.remote); desu.hubBuilder.wakeSleepers wakes the worker for them."
    )
  ];

  options.desu.hubBuilder = {
    remote = lib.mkOption {
      type = lib.types.bool;
      default = inFleet;
      defaultText = lib.literalExpression "this machine is one of modules/hub-nodes.nix's nodes";
      description = ''
        Offer this machine's Nix builds to the fleet's builders, each by what
        it can give right now (/run/hub-capacity/nix-machines). A build
        nobody has room for runs here.
      '';
    };
    wakeSleepers = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "List sleeping builders (the worker) too: Nix wakes them when it connects.";
    };
  };

  config = lib.mkMerge [
    # --- every fleet machine: measure, report, keep the build files current
    (lib.mkIf inFleet {
      systemd.services.hub-capacity = {
        description = "Measure and report the CPU this machine has free for builds (hub capacity)";
        wantedBy = [ "multi-user.target" ];
        after = [
          "network-online.target"
          "tailscaled.service"
        ];
        wants = [ "network-online.target" ];
        environment.HUB_CONFIG = hubConfig;
        serviceConfig = {
          ExecStart = lib.escapeShellArgs (
            [
              (lib.getExe pkgs.desu.hub)
              "capacity"
              "daemon"
              "--dir"
              dir
              "--key"
              key
            ]
            ++ lib.optionals buildServer [
              "--own"
              "/sys/fs/cgroup/${buildSlice}/sccache-dist-server.service"
            ]
            ++ lib.optionals cfg.remote [
              "--nix-machines"
              "${dir}/nix-machines"
            ]
            ++ lib.optional cfg.wakeSleepers "--wake-sleepers"
          );
          DynamicUser = true;
          # Read by root (nix-daemon, the build server) and the node exporter.
          RuntimeDirectory = "hub-capacity";
          RuntimeDirectoryMode = "0755";
          # Not RuntimeDirectoryPreserve: with DynamicUser that moves the
          # directory under /run/private (root only), out of the node
          # exporter's and the user's reach. Until a restarted daemon has
          # rewritten the builders file (30 s), Nix builds locally.
          Restart = "always";
          RestartSec = 10;
          ProtectSystem = "strict";
          ProtectHome = true;
          PrivateTmp = true;
          NoNewPrivileges = true;
        };
      };
      # hub_build_free_threads and hub_build_limit_threads on status.desu.re.
      services.prometheus.exporters.node.extraFlags = [
        "--collector.textfile.directory=${dir}/prom"
      ];
    })

    # --- a builder: the store protocol on 2222, tailnet only
    (lib.mkIf isBuilder {
      nix.sshServe = {
        enable = true;
        write = true;
        trusted = true;
        protocol = "ssh-ng";
        keys = [ (builtins.readFile ../keys/hub-builder.pub) ];
      };
      # Tailscale SSH owns 22 on the tailnet (tailscaled answers it, not
      # OpenSSH), and nothing listens on the LAN.
      services.openssh = {
        enable = true;
        ports = [ port ];
        openFirewall = false;
        settings = {
          PasswordAuthentication = false;
          KbdInteractiveAuthentication = false;
          PermitRootLogin = "no";
          # The builds' user alone (the worker adds desu: hosts/worker).
          AllowUsers = lib.mkDefault [ "nix-ssh" ];
        };
      };
      networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ port ];
    })

    # --- a builder that keeps some of itself back (desu)
    (lib.mkIf (quota != null) {
      systemd.slices.hub-builds = {
        description = "The fleet's builds: Nix and sccache-dist, under one CPU quota";
        sliceConfig.CPUQuota = quota;
      };
      systemd.services.nix-daemon.serviceConfig.Slice = "hub-builds.slice";
      systemd.services.sccache-dist-server.serviceConfig = lib.mkIf buildServer {
        Slice = "hub-builds.slice";
      };
    })

    # --- sending builds away: the builders, and the file that weighs them
    (lib.mkIf (inFleet && builders != { }) {
      programs.ssh.extraConfig = lib.concatStrings (lib.mapAttrsToList sshEntry builders);
    })
    (lib.mkIf (inFleet && cfg.remote) {
      nix.distributedBuilds = true;
      nix.settings = {
        # Rewritten every 30s by hub-capacity; missing, Nix builds here.
        builders = "@${dir}/nix-machines";
        # Builders fetch from the caches themselves instead of through us.
        builders-use-substitutes = true;
      };
    })
  ];
}
