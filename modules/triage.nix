# The triage bot (docs/triage.md): a GitHub App that labels new issues and pull
# requests and points out likely duplicate issues, on every repository it is
# installed on, with two small models on desu's GTX 1060.
#
#   - The proprietary NVIDIA driver, 580 legacy branch: the last that supports
#     Pascal (nvidia-open does not, nouveau cannot reclock it). llama.cpp uses
#     it through Vulkan, so no CUDA toolkit is built (CUDA 13 dropped Pascal).
#   - llama-triage-chat: Qwen3-4B-Instruct-2507 (Q4_K_M) picks labels, its
#     answer constrained by a JSON schema to the repository's own labels.
#   - llama-triage-embed: Qwen3-Embedding-0.6B (Q8_0) for duplicate search.
#   - triage: every five minutes, polls GitHub as the App. No webhook, so
#     nothing on desu is reachable from GitHub or the internet.
#
# Both servers listen on 127.0.0.1 only and may not talk to anything else; the
# bot may only reach them and api.github.com, and holds nothing but the App's
# key. What the App may do on GitHub is set by its permissions (issues and pull
# requests: write; no contents, no actions, no administration) and narrowed
# further by triage.py (docs/triage.md, "Security").
{ config, lib, pkgs, ... }:
let
  cfg = config.desu.triage;

  llama = pkgs.llama-cpp.override { vulkanSupport = true; };

  # Pinned to a revision of each Hugging Face repository; the hash is the LFS
  # object id, so a changed file fails the fetch. Both Apache-2.0.
  chatModel = pkgs.fetchurl {
    name = "Qwen3-4B-Instruct-2507-Q4_K_M.gguf";
    url = "https://huggingface.co/unsloth/Qwen3-4B-Instruct-2507-GGUF/resolve/a06e946bb6b655725eafa393f4a9745d460374c9/Qwen3-4B-Instruct-2507-Q4_K_M.gguf";
    sha256 = "3605803b982cb64aead44f6c1b2ae36e3acdb41d8e46c8a94c6533bc4c67e597";
  };
  embedModel = pkgs.fetchurl {
    name = "Qwen3-Embedding-0.6B-Q8_0.gguf";
    url = "https://huggingface.co/Qwen/Qwen3-Embedding-0.6B-GGUF/resolve/370f27d7550e0def9b39c1f16d3fbaa13aa67728/Qwen3-Embedding-0.6B-Q8_0.gguf";
    sha256 = "06507c7b42688469c4e7298b0a1e16deff06caf291cf0a5b278c308249c3e439";
  };

  python = pkgs.python3.withPackages (ps: [
    ps.pyjwt
    ps.cryptography
  ]);

  settings = pkgs.writeText "triage.json" (
    builtins.toJSON {
      inherit (cfg)
        owners
        denyLabels
        maxLabels
        maxActionsPerRepo
        duplicateThreshold
        duplicateComments
        backfillLimit
        ;
      chatUrl = "http://127.0.0.1:${toString cfg.chatPort}";
      embedUrl = "http://127.0.0.1:${toString cfg.embedPort}";
    }
  );

  triage = pkgs.writeShellScriptBin "triage" ''
    exec ${python}/bin/python3 ${../triage/triage.py} --config ${settings} "$@"
  '';

  # Shared by every unit here.
  hardening = {
    DynamicUser = true;
    NoNewPrivileges = true;
    CapabilityBoundingSet = "";
    AmbientCapabilities = "";
    ProtectSystem = "strict";
    ProtectHome = true;
    PrivateTmp = true;
    PrivateUsers = true;
    ProtectKernelTunables = true;
    ProtectKernelModules = true;
    ProtectKernelLogs = true;
    ProtectControlGroups = true;
    ProtectClock = true;
    ProtectHostname = true;
    ProtectProc = "invisible";
    ProcSubset = "pid";
    RestrictNamespaces = true;
    RestrictRealtime = true;
    RestrictSUIDSGID = true;
    LockPersonality = true;
    RemoveIPC = true;
    SystemCallArchitectures = "native";
    SystemCallFilter = [
      "@system-service"
      "~@privileged"
    ];
    RestrictAddressFamilies = [
      "AF_INET"
      "AF_INET6"
      "AF_UNIX"
    ];
    UMask = "0077";
  };

  llamaServer = name: port: args: {
    description = "llama.cpp server for the triage bot (${name})";
    wantedBy = [ "multi-user.target" ];
    # The driver loads late in the boot. Without it llama.cpp falls back to the
    # CPU and stays there, so a start that sees no GPU fails and is retried
    # (a new start also looks up the DeviceAllow nodes again).
    after = [ "nvidia-persistenced.service" ];
    wants = [ "nvidia-persistenced.service" ];
    environment = {
      HOME = "/var/cache/llama-triage-${name}";
      XDG_CACHE_HOME = "/var/cache/llama-triage-${name}";
    };
    serviceConfig = hardening // {
      ExecStartPre = pkgs.writeShellScript "llama-triage-gpu" ''
        ${llama}/bin/llama-server --list-devices 2>/dev/null | ${pkgs.gnugrep}/bin/grep -q Vulkan0
      '';
      ExecStart = lib.escapeShellArgs (
        [
          "${llama}/bin/llama-server"
          "--host"
          "127.0.0.1"
          "--port"
          (toString port)
          "--n-gpu-layers"
          "999"
          "--parallel"
          "1"
          "--no-webui"
        ]
        ++ args
      );
      CacheDirectory = "llama-triage-${name}";
      Restart = "on-failure";
      RestartSec = 10;
      # The GPU, and nothing else from /dev; the driver's nodes are 0666.
      PrivateDevices = false;
      DevicePolicy = "closed";
      DeviceAllow = [
        "/dev/nvidiactl rw"
        "/dev/nvidia0 rw"
        "/dev/nvidia-uvm rw"
        "/dev/nvidia-uvm-tools rw"
        "/dev/nvidia-modeset rw"
        "char-drm rw"
      ];
      SupplementaryGroups = [
        "video"
        "render"
      ];
      # Answers on 127.0.0.1, talks to nothing.
      IPAddressAllow = "localhost";
      IPAddressDeny = "any";
      Nice = 5;
    };
  };
in
{
  options.desu.triage = {
    enable = lib.mkEnableOption "the triage bot (GitHub App) and its local models";
    owners = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "blockgameentity"
        "desu-re"
        "ExamWatcher"
        "O-Blocken"
        "desu-renai"
      ];
      description = ''
        GitHub accounts and organizations whose installations of the App are
        served. The App is public so that organizations can install it; an
        installation on any other account is ignored (and logged), so nobody
        else can put work on desu's GPU or have the bot act in their name.
      '';
    };
    denyLabels = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "duplicate"
        "invalid"
        "wontfix"
        "won't fix"
        "spam"
        "security"
        "help wanted"
        "good first issue"
        "do not merge"
        "breaking change"
        "release"
        "dependencies"
        "status: *"
        "priority: *"
      ];
      description = "Labels the bot never applies: shell globs, case ignored. Maintainer decisions, workflow state, and labels other tools own.";
    };
    maxLabels = lib.mkOption {
      type = lib.types.ints.between 1 5;
      default = 3;
    };
    maxActionsPerRepo = lib.mkOption {
      type = lib.types.ints.positive;
      default = 10;
      description = "New items handled per repository per run; the rest wait for the next run (a flood cannot turn into a flood of bot actions).";
    };
    duplicateThreshold = lib.mkOption {
      type = lib.types.numbers.between 0 1;
      default = 0.87;
      description = "Cosine similarity from which an issue gets the duplicate comment. Calibrate with `triage --repo ... --backtest N` (docs/triage.md).";
    };
    duplicateComments = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Post the fixed duplicate comment. Off: matches are only logged.";
    };
    backfillLimit = lib.mkOption {
      type = lib.types.ints.positive;
      default = 2000;
      description = "Existing issues learned (for duplicate search) when a repository is first seen.";
    };
    interval = lib.mkOption {
      type = lib.types.str;
      default = "*:0/5";
    };
    chatPort = lib.mkOption {
      type = lib.types.port;
      default = 8091;
    };
    embedPort = lib.mkOption {
      type = lib.types.port;
      default = 8092;
    };
    appIdFile = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/secrets/triage-app-id";
      description = "The App's numeric ID.";
    };
    appKeyFile = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/secrets/triage-app-key.pem";
      description = "The App's private key (PEM), as GitHub generated it. Never a store path.";
    };
  };

  config = lib.mkIf cfg.enable {
    nixpkgs.config.allowUnfreePredicate =
      pkg:
      builtins.elem (lib.getName pkg) [
        "nvidia-x11"
        "nvidia-kernel-modules"
        "nvidia-persistenced"
        "nvidia-settings"
      ];
    # Headless: the option is how NixOS selects the driver; no X server runs.
    services.xserver.videoDrivers = [ "nvidia" ];
    hardware.graphics.enable = true;
    hardware.nvidia = {
      package = config.boot.kernelPackages.nvidiaPackages.legacy_580;
      open = false;
      modesetting.enable = true;
      nvidiaSettings = false;
      # Keeps the GPU initialized with no display client, so a model loads
      # without the driver's cold start and the card idles in its low state.
      nvidiaPersistenced = true;
    };

    environment.systemPackages = [ triage ];

    systemd.services.llama-triage-chat = llamaServer "chat" cfg.chatPort [
      "--model"
      "${chatModel}"
      "--ctx-size"
      "6144"
      "--jinja"
    ];
    systemd.services.llama-triage-embed = llamaServer "embed" cfg.embedPort [
      "--model"
      "${embedModel}"
      "--embeddings"
      "--pooling"
      "last"
      "--ctx-size"
      "4096"
      "--batch-size"
      "4096"
      # Last-token pooling can split an input over several of these; 4096 would
      # reserve 2.7 GB of VRAM for compute and not fit next to the chat model.
      "--ubatch-size"
      "512"
    ];

    systemd.services.triage = {
      description = "Triage bot: label and duplicate-check new GitHub issues and pull requests";
      after = [
        "network-online.target"
        "llama-triage-chat.service"
        "llama-triage-embed.service"
      ];
      wants = [ "network-online.target" ];
      requires = [
        "llama-triage-chat.service"
        "llama-triage-embed.service"
      ];
      unitConfig.ConditionPathExists = [
        cfg.appIdFile
        cfg.appKeyFile
      ];
      serviceConfig = hardening // {
        Type = "oneshot";
        ExecStart = "${triage}/bin/triage";
        LoadCredential = [
          "app-id:${cfg.appIdFile}"
          "app-key:${cfg.appKeyFile}"
        ];
        StateDirectory = "triage";
        PrivateDevices = true;
        MemoryDenyWriteExecute = true;
        TimeoutStartSec = "1h";
        Nice = 10;
      };
    };
    systemd.timers.triage = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = cfg.interval;
        Persistent = true;
      };
    };
  };
}
