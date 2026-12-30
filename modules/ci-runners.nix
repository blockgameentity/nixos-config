{ config, lib, pkgs, ... }:
let
  cfg = config.services.disposableRunners;
  onDemand = cfg.queueCredentials != null || cfg.queueMirror != null;
  poolList = lib.mapAttrsToList (name: pool: pool // { inherit name; baseName = name; }) cfg.pools;
  # Append burst controllers so increasing capacity preserves existing taps.
  burst = lib.concatMap (pool: lib.genList (n: pool // {
    name = "burst-${pool.name}-${toString (n + 1)}";
  }) pool.extraSlots) poolList;
  reservation = pool: pool.memoryMiB + 1024;
  slots = lib.imap1 (index: pool: pool // {
    number = index;
    tap = "ci-tap${toString index}";
    address = "10.203.${toString index}";
  }) (poolList ++ burst);
  legacySlots = lib.optional (cfg.pools == { }) (cfg // {
    name = "legacy";
    baseName = "legacy";
    priority = 5;
    number = 1;
    tap = "ci-tap1";
    address = "10.203.1";
    organization = null;
    runnerGroup = null;
    guest = "linux";
    trust = "private";
    allowedTcpPorts = [ 22 80 443 ];
    egressMBytesPerSecond = null;
    newConnectionsPerSecond = null;
  });
  allSlots = if cfg.pools == { } then legacySlots else slots;
  json = pkgs.formats.json { };
  # The golden image a macOS or Windows pool clones (docs/macos-ci.md, docs/windows-ci.md).
  goldenDisk = pool: "${cfg.${pool.guest}.imageDir}/disk.qcow2";
  runnerConfig = pool: json.generate "runner-${pool.name}.json" {
          inherit (pool) trust repository organization runnerGroup labels cpus memoryMiB diskGiB ttlSeconds priority tap address;
          inherit (cfg) minimumFreeGiB cpuBudget memoryBudgetMiB;
          reservationMiB = reservation pool;
          inherit onDemand;
          # A Windows guest cold-boots: only the Linux and macOS images have the restore protocol.
          snapshots = cfg.snapshots && pool.guest != "windows";
          inherit (pool) guest;
          qemuArgs = builtins.fromJSON (builtins.readFile ../ci/qemu-${pool.guest}.json);
          image = if pool.guest == "linux" then cfg.image else goldenDisk pool;
          windows = if pool.guest != "windows" then null else {
            runner = "${cfg.windows.runner}";
            jobScript = "${../ci/windows/run.ps1}";
          };
          macos = if pool.guest != "macos" then null else {
            ovmfCode = "${cfg.macos.imageDir}/OVMF_CODE.fd";
            ovmfVars = "${cfg.macos.imageDir}/vars.fd";
            opencore = "${cfg.macos.imageDir}/OpenCore.qcow2";
            runner = "${cfg.macos.runner}";
            resumeScript = "${../ci/macos/resume.sh}";
            jobScript = "${../ci/macos/run.sh}";
          };
          name = "${config.networking.hostName}-ci-${pool.name}";
          qemu = "${pkgs.qemu_kvm}/bin/qemu-system-x86_64";
          qemuImg = "${pkgs.qemu_kvm}/bin/qemu-img";
        };
  blocked = [ "0.0.0.0/8" "10.0.0.0/8" "100.64.0.0/10" "127.0.0.0/8" "169.254.0.0/16" "172.16.0.0/12" "192.0.0.0/24" "192.0.2.0/24" "192.168.0.0/16" "198.18.0.0/15" "198.51.100.0/24" "203.0.113.0/24" "224.0.0.0/4" "240.0.0.0/4" ] ++ cfg.blockedIPv4;
  rules = pkgs.writeText "ci-firewall.nft" ''
    table inet ci_isolation {
      # Filled by ci-network.service at start from blockedIPv4File, so the real
      # origin address never enters the repository or the world-readable store.
      set blocked_origin {
        type ipv4_addr
        flags interval
      }
      chain postrouting {
        type nat hook postrouting priority srcnat; policy accept;
        ip saddr 10.203.0.0/16 oifname != "ci-tap*" masquerade
      }
      chain input {
        type filter hook input priority -200; policy accept;
        iifname "ci-tap*" drop
      }
      chain forward {
        type filter hook forward priority -200; policy accept;
        iifname "ci-tap*" meta nfproto ipv6 drop
        oifname "ci-tap*" meta nfproto ipv6 drop
        ${lib.concatMapStringsSep "\n" (pool: ''iifname "${pool.tap}" ip saddr != ${pool.address}.2 drop'') allSlots}
        iifname "ci-tap*" ip daddr { ${lib.concatStringsSep ", " blocked} } drop
        iifname "ci-tap*" ip daddr @blocked_origin drop
        iifname "ci-tap*" udp dport { 123, 1900, 5353 } drop
        ${lib.concatStringsSep "\n" (lib.filter (r: r != "") (map limitRules allSlots))}
        iifname "ci-tap*" ip daddr { 1.1.1.1, 1.0.0.1 } udp dport 53 accept
        iifname "ci-tap*" ip daddr { 1.1.1.1, 1.0.0.1 } tcp dport 53 accept
        ${lib.concatMapStringsSep "\n" (pool: ''iifname "${pool.tap}" tcp dport { ${lib.concatMapStringsSep ", " toString pool.allowedTcpPorts} } accept'') allSlots}
        iifname "ci-tap*" udp dport 443 accept
        iifname "ci-tap*" drop
        oifname "ci-tap*" ct state established,related accept
        oifname "ci-tap*" drop
      }
    }
  '';
  # A guest's upload bandwidth and connection rate, policed on the way out:
  # excess packets are dropped, so a hostile job can neither saturate the uplink
  # nor scan or flood from this address at line rate.
  # The golden macOS image's tools (docs/macos-ci.md), on hosts with a macOS pool.
  ciMacos = pkgs.writeShellApplication {
    name = "ci-macos";
    runtimeInputs = with pkgs; [ coreutils gnused openssh qemu_kvm socat ];
    text = builtins.replaceStrings [ "@guest@" "@busybox@" ] [ "${../ci/macos/guest}" "${pkgs.busybox}/bin/busybox" ]
      (builtins.readFile ../ci/macos/ci-macos.sh);
  };
  limitRules = pool: lib.concatStringsSep "\n" (
    lib.optional (pool.egressMBytesPerSecond != null)
      ''iifname "${pool.tap}" limit rate over ${toString pool.egressMBytesPerSecond} mbytes/second burst ${toString (2 * pool.egressMBytesPerSecond)} mbytes drop''
    ++ lib.optional (pool.newConnectionsPerSecond != null)
      ''iifname "${pool.tap}" ct state new limit rate over ${toString pool.newConnectionsPerSecond}/second burst ${toString (5 * pool.newConnectionsPerSecond)} packets drop''
  );
  poolOptions = { name, config, ... }: let public = config.trust == "public"; in {
    options = {
      trust = lib.mkOption {
        type = lib.types.enum [ "private" "public" ];
        default = "private";
        description = ''
          Who may run jobs. "private": only private repositories (an organization
          group must not allow public ones). "public": one public repository whose fork
          pull requests run only after a maintainer approves them, with a read-only
          GITHUB_TOKEN. The controller checks these GitHub settings before every job
          and refuses jobs while they do not hold. Public pools also get the stricter
          network defaults below.
        '';
      };
      extraSlots = lib.mkOption {
        type = lib.types.ints.between 0 16;
        default = 0;
        description = "Additional on-demand controllers with this pool's exact permissions, labels and VM configuration.";
      };
      priority = lib.mkOption {
        type = lib.types.ints.between 0 9;
        default = 5;
        description = "Place in the host's queue: 0 first, 9 last, the oldest run first within one priority. Never stops a running VM.";
      };
      allowedTcpPorts = lib.mkOption {
        type = lib.types.listOf lib.types.port;
        default = if public then [ 80 443 ] else [ 22 80 443 ];
        description = "Outbound TCP ports besides DNS. Public pools leave out SSH (outbound brute force from this address).";
      };
      egressMBytesPerSecond = lib.mkOption {
        type = lib.types.nullOr lib.types.ints.positive;
        default = if public then 10 else null;
        description = "Upload cap in MB/s (null: none).";
      };
      newConnectionsPerSecond = lib.mkOption {
        type = lib.types.nullOr lib.types.ints.positive;
        default = if public then 20 else null;
        description = "New outbound connections per second, burst 5x (null: none).";
      };
      repository = lib.mkOption { type = lib.types.nullOr (lib.types.strMatching "[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+"); default = null; };
      organization = lib.mkOption { type = lib.types.nullOr (lib.types.strMatching "[A-Za-z0-9][A-Za-z0-9-]*"); default = null; };
      runnerGroup = lib.mkOption { type = lib.types.nullOr lib.types.str; default = null; description = "Required named organization runner group; its repository and workflow policies are authorization boundaries."; };
      tokenFile = lib.mkOption { type = lib.types.str; description = "Host-only token scoped to this repository (repository Administration: write) or organization (organization Self-hosted runners: write)."; };
      guest = lib.mkOption {
        type = lib.types.enum [ "linux" "macos" "windows" ];
        default = "linux";
        description = ''
          The guest each job boots. "linux": the NixOS image (ci/guest.nix). "macos": a
          clone of the golden macOS image under macos.imageDir (docs/macos-ci.md).
          "windows": a clone of the golden Windows image under windows.imageDir
          (docs/windows-ci.md). The service waits until its golden image exists.
        '';
      };
      labels = lib.mkOption { type = lib.types.listOf lib.types.str; default = [ "self-hosted" { linux = "Linux"; macos = "macOS"; windows = "Windows"; }.${config.guest} "X64" "ci-${name}-x64" ]; };
      cpus = lib.mkOption { type = lib.types.ints.between 1 8; default = 4; };
      memoryMiB = lib.mkOption { type = lib.types.ints.between 1024 16384; default = 12288; };
      diskGiB = lib.mkOption { type = lib.types.ints.between 20 100; default = 80; };
      ttlSeconds = lib.mkOption { type = lib.types.ints.between 300 14400; default = 3600; };
    };
  };
in {
  options.services.disposableRunners = {
    enable = lib.mkEnableOption "single-job KVM GitHub runners";
    image = lib.mkOption { type = lib.types.path; description = "Immutable qcow2 guest image"; };
    # Kept for existing single-repository configurations; new deployments use pools.
    repository = lib.mkOption { type = lib.types.strMatching "[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+"; default = "unused/legacy"; };
    tokenFile = lib.mkOption { type = lib.types.str; default = "/var/lib/secrets/ci-token"; };
    pools = lib.mkOption { type = lib.types.attrsOf (lib.types.submodule poolOptions); default = { }; description = "One isolated single-job VM per named organization or repository pool."; };
    blockedIPv4 = lib.mkOption { type = lib.types.listOf lib.types.str; default = [ ]; description = "Additional origin/public and infrastructure CIDRs denied to jobs"; };
    blockedIPv4File = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "/var/lib/secrets/ci-blocked-ipv4";
      description = "Runtime file, one IPv4 CIDR per line (# comments allowed), loaded into the guest deny set at start. The service fails closed if it is missing or empty.";
    };
    optionalSecrets = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Guard ci-network, ci-demand, ci-snapshots, and each ci-runner-* unit with
        ConditionPathExists on its secret files so a secondary burst host can
        switch cleanly before secrets are copied over.
      '';
    };
    snapshots = lib.mkEnableOption "validated pre-registration QEMU restore points";
    queueCredentials = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Path to a gh hosts.yml with Actions read access. Enables on-demand VMs.";
    };
    serveQueuePort = lib.mkOption {
      type = lib.types.nullOr lib.types.port;
      default = null;
      description = "Expose /run/ci-demand/jobs.json read-only over tailscale0 on this TCP port so secondary burst hosts mirror the hub's queue without spending GitHub API quota.";
    };
    queueMirror = lib.mkOption {
      type = lib.types.nullOr (lib.types.submodule {
        options = {
          url = lib.mkOption {
            type = lib.types.str;
            example = "http://desu.taile365fb.ts.net:9277/jobs.json";
            description = "Tailnet URL of the hub's ci-demand-serve /jobs.json endpoint.";
          };
          remotePrefix = lib.mkOption {
            type = lib.types.str;
            default = "desu-ci-";
            description = "Default prefix for unmapped pool keys on the hub.";
          };
          sourceMap = lib.mkOption {
            type = lib.types.attrsOf lib.types.str;
            default = { };
            description = "Override map from local pool baseName to the remote key in the hub's jobs.json.";
          };
        };
      });
      default = null;
      description = "Mirror the hub's /run/ci-demand/jobs.json instead of polling GitHub directly. Avoids doubling GitHub API rate-limit usage and inherits hub webhook responsiveness.";
    };
    # Legacy single-pool resource settings remain available for imported users.
    count = lib.mkOption { type = lib.types.ints.between 1 2; default = 1; };
    labels = lib.mkOption { type = lib.types.listOf lib.types.str; default = [ "self-hosted" "Linux" "X64" "ci-public-x64" ]; };
    cpus = lib.mkOption { type = lib.types.ints.between 1 8; default = 4; };
    memoryMiB = lib.mkOption { type = lib.types.ints.between 1024 16384; default = 12288; };
    diskGiB = lib.mkOption { type = lib.types.ints.between 20 100; default = 80; };
    ttlSeconds = lib.mkOption { type = lib.types.ints.between 300 14400; default = 3600; };
    minimumFreeGiB = lib.mkOption { type = lib.types.ints.positive; default = 150; };
    memoryBudgetMiB = lib.mkOption {
      type = lib.types.nullOr lib.types.ints.positive;
      default = null;
      description = "Host budget for running guests including 1 GiB per QEMU process. Reservations round up to 256 MiB.";
    };
    cpuBudget = lib.mkOption {
      type = lib.types.nullOr lib.types.ints.positive;
      default = null;
      description = ''
        vCPUs the on-demand VMs of every pool share. A VM boots only once its vCPUs fit
        and no older run is waiting (desmonika seats), so projects queued at once take
        turns at full width instead of oversubscribing the host. Null: no host limit.
      '';
    };
    windows = {
      imageDir = lib.mkOption {
        type = lib.types.str;
        default = "/var/lib/ci-windows/image";
        description = "Holds the golden Windows image that Windows pools clone, disk.qcow2: readable by ci-vm, replaced only by a rename (docs/windows-ci.md).";
      };
      runner = lib.mkOption {
        type = lib.types.path;
        default = pkgs.fetchurl {
          url = "https://github.com/actions/runner/releases/download/v2.339.0/actions-runner-win-x64-2.339.0.zip";
          hash = "sha256-SeIkNJhbVa+6E+FzAb2ypn7uBD9VKPZfJhpufdor/e0=";
        };
        description = "The GitHub Actions runner a Windows job runs, sent on its job disk.";
      };
    };
    macos = {
      imageDir = lib.mkOption {
        type = lib.types.str;
        default = "/var/lib/ci-macos/image";
        description = ''
          The published golden macOS image that macOS pools clone: disk.qcow2, vars.fd
          (its NVRAM), OpenCore.qcow2 and OVMF_CODE.fd, readable by ci-vm and never
          written while pools run (docs/macos-ci.md).
        '';
      };
      runner = lib.mkOption {
        type = lib.types.path;
        default = pkgs.fetchurl {
          url = "https://github.com/actions/runner/releases/download/v2.339.0/actions-runner-osx-x64-2.339.0.tar.gz";
          hash = "sha256-xx/dO4VE2WaQYZmVMySTx14Qb4R4StviFa/B40fkZ2M=";
        };
        description = "The GitHub Actions runner a macOS job runs, sent on its job disk.";
      };
    };
  };
  config = lib.mkIf cfg.enable {
    assertions = [
      { assertion = cfg.blockedIPv4 != [ ] || cfg.blockedIPv4File != null; message = "Set disposableRunners.blockedIPv4File (or blockedIPv4) to production origin IPs before enabling CI."; }
      { assertion = burst == [] || cfg.memoryBudgetMiB != null; message = "Burst controllers require a memory budget."; }
      { assertion = cfg.memoryBudgetMiB == null || (cfg.cpuBudget != null && onDemand); message = "Memory admission requires on-demand scheduling and a CPU budget."; }
      { assertion = !(cfg.queueCredentials != null && cfg.queueMirror != null); message = "Set either queueCredentials or queueMirror, not both."; }
      { assertion = cfg.serveQueuePort == null || cfg.queueCredentials != null; message = "serveQueuePort requires queueCredentials (only the polling hub serves the queue)."; }
      { assertion = lib.length (lib.unique (map (p: p.name) allSlots)) == lib.length allSlots; message = "CI burst controller name collision."; }
      # One-based slot N uses 10.203.N.1/30 and .2 inside the NAT /16.
      { assertion = lib.length allSlots <= 255; message = "At most 255 CI pools fit the reserved guest address range."; }
    ] ++ lib.map (pool: {
      assertion = cfg.memoryBudgetMiB == null || (lib.div (reservation pool + 255) 256) <= (lib.div cfg.memoryBudgetMiB 256);
      message = "CI pool ${pool.name} cannot fit the host memory budget.";
    }) allSlots ++ lib.map (pool: {
      assertion = cfg.cpuBudget == null || pool.cpus <= cfg.cpuBudget;
      message = "CI pool ${pool.name} has more vCPUs than disposableRunners.cpuBudget, so it could never boot.";
    }) allSlots ++ lib.map (pool: {
      assertion = (pool.repository == null) != (pool.organization == null) && (pool.organization == null || pool.runnerGroup != null);
      message = "CI pool ${pool.name} needs exactly one repository or organization; organization pools require a named runner group.";
    }) allSlots ++ lib.map (pool: {
      assertion = pool.trust != "public" || pool.repository != null;
      message = "CI pool ${pool.name} is public: public pools serve exactly one repository, never an organization.";
    }) allSlots;
    environment.systemPackages = lib.optional (lib.any (pool: pool.guest == "macos") allSlots) ciMacos;
    networking.firewall.interfaces.tailscale0.allowedTCPPorts = lib.optional (cfg.serveQueuePort != null) cfg.serveQueuePort;
    boot.kernelModules = [ "kvm-intel" "tun" ];
    boot.kernel.sysctl."net.ipv4.ip_forward" = 1;
    users.groups.ci-vm = { };
    users.users.ci-vm = { isSystemUser = true; group = "ci-vm"; extraGroups = [ "kvm" ]; };
    systemd.tmpfiles.rules = lib.optional onDemand
      "d /run/ci-claims 0700 ci-vm ci-vm 1d";
    systemd.slices.ci-runners = {
      description = "Disposable KVM CI runners";
    };
    systemd.timers.ci-snapshots = lib.mkIf cfg.snapshots {
      wantedBy = [ "timers.target" ];
      timerConfig = { OnBootSec = "2min"; OnUnitInactiveSec = "15min"; };
    };
    systemd.services = lib.optionalAttrs cfg.snapshots {
      ci-snapshots = {
        wantedBy = [ "multi-user.target" ];
        unitConfig = lib.optionalAttrs (cfg.optionalSecrets && cfg.blockedIPv4File != null) {
          ConditionPathExists = cfg.blockedIPv4File;
        };
        serviceConfig = {
          Type = "oneshot";
          Slice = "ci-runners.slice";
          User = "ci-vm";
          Group = "ci-vm";
          SupplementaryGroups = [ "kvm" ];
          StateDirectory = "ci-snapshots";
          StateDirectoryMode = "0700";
          ExecStart = "${lib.getExe pkgs.desmonika} snapshots ${lib.concatMapStringsSep " " (pool: toString (runnerConfig pool)) (lib.filter (pool: pool.guest != "windows") allSlots)}";
          TimeoutStartSec = "30min";
          PrivateNetwork = true;
          PrivateTmp = true;
          ProtectSystem = "strict";
          ProtectHome = true;
          NoNewPrivileges = true;
          Nice = 15;
          CPUWeight = 10;
          IOWeight = 10;
        };
      };
    } // lib.optionalAttrs (cfg.serveQueuePort != null) {
      ci-demand-serve = {
        description = "Read-only tailnet mirror of /run/ci-demand/jobs.json";
        wantedBy = [ "multi-user.target" ];
        after = [ "ci-demand.service" "tailscaled.service" ];
        serviceConfig = {
          DynamicUser = true;
          ReadOnlyPaths = [ "/run/ci-demand" ];
          ExecStart = "${pkgs.python3}/bin/python3 ${pkgs.writeText "ci-demand-serve.py" ''
            import http.server, os, socketserver, time

            PATH = "/run/ci-demand/jobs.json"
            PORT = ${toString cfg.serveQueuePort}

            class Handler(http.server.BaseHTTPRequestHandler):
                def do_GET(self):
                    if self.path != "/jobs.json":
                        self.send_error(404)
                        return
                    try:
                        st = os.stat(PATH)
                        if time.time() - st.st_mtime > 150:
                            self.send_error(503, "stale queue")
                            return
                        with open(PATH, "rb") as f:
                            data = f.read()
                    except FileNotFoundError:
                        self.send_error(503, "queue unavailable")
                        return
                    self.send_response(200)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(data)))
                    self.end_headers()
                    self.wfile.write(data)
                def log_message(self, fmt, *args):
                    pass

            class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
                allow_reuse_address = True
                daemon_threads = True

            Server(("0.0.0.0", PORT), Handler).serve_forever()
          ''}";
          Restart = "always";
          RestartSec = 5;
          MemoryMax = "32M";
          ProtectHome = true;
          ProtectSystem = "strict";
          PrivateTmp = true;
          NoNewPrivileges = true;
        };
      };
    } // lib.optionalAttrs (cfg.queueMirror != null) {
      ci-demand = let
        mapping = json.generate "ci-demand-map.json" (lib.listToAttrs (map (pool: {
          name = "${config.networking.hostName}-ci-${pool.name}";
          value = cfg.queueMirror.sourceMap.${pool.baseName} or "${cfg.queueMirror.remotePrefix}${pool.baseName}";
        }) allSlots));
      in {
        description = "Mirror hub CI demand queue into /run/ci-demand/jobs.json";
        wantedBy = [ "multi-user.target" ];
        after = [ "network-online.target" "tailscaled.service" ];
        wants = [ "network-online.target" ];
        unitConfig = lib.optionalAttrs (cfg.optionalSecrets && cfg.blockedIPv4File != null) {
          ConditionPathExists = cfg.blockedIPv4File;
        };
        serviceConfig = {
          DynamicUser = true;
          RuntimeDirectory = "ci-demand";
          ExecStart = "${pkgs.python3}/bin/python3 ${pkgs.writeText "ci-demand-mirror.py" ''
            import json, os, sys, time, urllib.request

            URL = ${builtins.toJSON cfg.queueMirror.url}
            with open(${builtins.toJSON (toString mapping)}) as f:
                MAP = json.load(f)
            OUT = os.path.join(os.environ["RUNTIME_DIRECTORY"], "jobs.json")
            TMP = OUT + ".tmp"
            last_err = None

            while True:
                try:
                    with urllib.request.urlopen(URL, timeout=10) as resp:
                        raw = json.loads(resp.read())
                    out = {"_order": raw.get("_order", {})}
                    for local_key, remote_key in MAP.items():
                        out[local_key] = raw.get(remote_key, [])
                    with open(TMP, "w") as f:
                        json.dump(out, f)
                    os.chmod(TMP, 0o644)
                    os.replace(TMP, OUT)
                    if last_err is not None:
                        print("Mirrored hub queue recovered", flush=True)
                        last_err = None
                except Exception as e:
                    msg = str(e)
                    if msg != last_err:
                        print(f"Queue mirror error: {msg}", file=sys.stderr, flush=True)
                        last_err = msg
                time.sleep(10)
          ''}";
          Restart = "always";
          RestartSec = 10;
          MemoryMax = "32M";
          ProtectHome = true;
          ProtectSystem = "strict";
          PrivateTmp = true;
          NoNewPrivileges = true;
        };
      };
    } // lib.optionalAttrs (cfg.queueCredentials != null) {
      ci-demand = {
        wantedBy = [ "multi-user.target" ];
        after = [ "network-online.target" ];
        wants = [ "network-online.target" ];
        unitConfig = lib.optionalAttrs cfg.optionalSecrets {
          ConditionPathExists = lib.optional (cfg.blockedIPv4File != null) cfg.blockedIPv4File ++ [ cfg.queueCredentials ];
        };
        path = [ pkgs.gh pkgs.coreutils ];
        serviceConfig = {
          DynamicUser = true;
          RuntimeDirectory = "ci-demand";
          LoadCredential = "hosts.yml:${cfg.queueCredentials}";
          Environment = [ "GH_PROMPT_DISABLED=1" "GH_NO_UPDATE_NOTIFIER=1" ];
          ExecStart = "${lib.getExe pkgs.desmonika} demand ${json.generate "ci-demand.json" (map (pool: {
            inherit (pool) repository organization runnerGroup labels;
            name = "${config.networking.hostName}-ci-${pool.name}";
          }) allSlots)}";
          Restart = "always";
          RestartSec = 60;
          ProtectHome = true;
          ProtectSystem = "strict";
          PrivateTmp = true;
          NoNewPrivileges = true;
        };
      };
    } // { ci-network = {
      wantedBy = [ "multi-user.target" ];
      after = [ "network.target" "firewall.service" "docker.service" ];
      unitConfig = lib.optionalAttrs (cfg.optionalSecrets && cfg.blockedIPv4File != null) {
        ConditionPathExists = cfg.blockedIPv4File;
      };
      path = with pkgs; [ iproute2 nftables ];
      serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
      script = ''
        if nft list table inet ci_isolation >/dev/null 2>&1; then nft delete table inet ci_isolation; fi
        nft -f ${rules}
        ${lib.optionalString (cfg.blockedIPv4File != null) ''
          test -s ${lib.escapeShellArg cfg.blockedIPv4File} || { echo "blockedIPv4File missing or empty; refusing guest networking" >&2; exit 1; }
          while read -r cidr; do
            case "$cidr" in ""|\#*) continue;; esac
            nft add element inet ci_isolation blocked_origin "{ $cidr }"
          done < ${lib.escapeShellArg cfg.blockedIPv4File}
        ''}
        ${lib.concatMapStringsSep "\n" (pool: ''
          ip tuntap add dev ${pool.tap} mode tap user ci-vm
          ip address add ${pool.address}.1/30 dev ${pool.tap}
          ip link set ${pool.tap} up
        '') allSlots}
      '';
      preStop = ''
        ${lib.concatMapStringsSep "\n" (pool: "ip link delete ${pool.tap} || true") allSlots}
        nft delete table inet ci_isolation || true
      '';
    }; } // lib.listToAttrs (map (pool: let
      conditionPaths =
        lib.optional (pool.guest != "linux") (goldenDisk pool)
        ++ lib.optionals cfg.optionalSecrets (
          [ pool.tokenFile ]
          ++ lib.optional (cfg.blockedIPv4File != null) cfg.blockedIPv4File
        );
    in lib.nameValuePair "ci-runner-${pool.name}" {
      # A deploy must not kill a running job. The unit restarts after every job
      # (Restart=always) and picks up its new definition then.
      restartIfChanged = false;
      wantedBy = [ "multi-user.target" ];
      requires = [ "ci-network.service" ];
      bindsTo = [ "ci-network.service" ];
      after = [ "ci-network.service" "network-online.target" ];
      wants = [ "network-online.target" ];
      # A macOS or Windows pool waits for its published golden image; secondary
      # burst hosts with optionalSecrets also wait for their provisioned secrets.
      unitConfig = lib.optionalAttrs (conditionPaths != [ ]) {
        ConditionPathExists = conditionPaths;
      };
      serviceConfig = {
        Slice = "ci-runners.slice";
        User = "ci-vm";
        Group = "ci-vm";
        SupplementaryGroups = [ "kvm" ];
        StateDirectory = "ci-runner-${pool.name}";
        StateDirectoryMode = "0700";
        LoadCredential = "github-token:${pool.tokenFile}";
        ExecStart = "${lib.getExe pkgs.desmonika} runner ${runnerConfig pool}";
        Restart = "always";
        RestartSec = if onDemand then 10 else 60;
        ReadWritePaths = lib.optional onDemand "/run/ci-claims";
        TimeoutStopSec = 60;
        KillMode = "control-group";
        Nice = 10;
        CPUWeight = 20;
        IOWeight = 20;
        MemoryMax = "${toString (reservation pool)}M";
        # The guest's vCPUs plus half a core for QEMU's I/O threads: a busy job
        # (or a miner) never takes more than it was given, whatever the weight.
        CPUQuota = "${toString (pool.cpus * 100 + 50)}%";
        TasksMax = 512;
        UMask = "0077";
        NoNewPrivileges = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        ProtectKernelTunables = true;
        ProtectControlGroups = true;
        RestrictSUIDSGID = true;
        DevicePolicy = "closed";
        DeviceAllow = [ "/dev/kvm rw" "/dev/net/tun rw" ];
        # QEMU needs no capability: the tap is created owned by ci-vm
        # (ci-network.service) and /dev/kvm is reached through the kvm group.
        CapabilityBoundingSet = "";
        AmbientCapabilities = "";
        ProtectKernelModules = true;
        ProtectKernelLogs = true;
        ProtectClock = true;
        ProtectHostname = true;
        ProtectProc = "invisible";
        RestrictNamespaces = true;
        LockPersonality = true;
        RestrictRealtime = true;
        SystemCallArchitectures = "native";
        # HTTPS to GitHub (and glibc's netlink address check); the tap is an ioctl.
        RestrictAddressFamilies = [ "AF_UNIX" "AF_INET" "AF_INET6" "AF_NETLINK" ];
      };
    }) allSlots);
  };
}
