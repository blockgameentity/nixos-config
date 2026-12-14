# mutq (blockgameentity/pkgs pkgs/mutq, docs/mutq.md): `mutq add OWNER/REPO` from any host
# queues a cargo-mutants pass on the server, which lets Claude Code fix the
# tests and opens a pull request. Every host gets the client, which forwards
# to the server over Tailscale SSH; the server sets `desu.mutq.server` and
# runs the queue (pueue) itself.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.desu.mutq;
  mutq = pkgs.desu.mutq; # github.com/blockgameentity/pkgs, pkgs/mutq
  wrapped =
    pkgs.runCommand "mutq-${mutq.version}"
      {
        nativeBuildInputs = [ pkgs.makeWrapper ];
        inherit (mutq) meta;
      }
      ''
        makeWrapper ${lib.getExe mutq} $out/bin/mutq ${
          if cfg.server then
            lib.escapeShellArgs [
              "--set"
              "MUTQ_LOCAL"
              "1"
              "--set"
              "MUTQ_CLAUDE"
              (lib.getExe cfg.claudePackage)
              "--set-default"
              "MUTQ_JOBS"
              (toString cfg.jobs)
              "--set"
              "MUTQ_PROFILES"
              (pkgs.writeText "mutq-profiles.json" (builtins.toJSON cfg.profiles))
              # Jobs run from pueue, whose environment is whatever `mutq add`
              # was called with; name the tools the job itself drives. cargo,
              # cargo-mutants and nextest come from the profile (home/rust.nix)
              # or the repo's own dev shell.
              "--prefix"
              "PATH"
              ":"
              (lib.makeBinPath [
                pkgs.git
                pkgs.gh
                pkgs.pueue
                pkgs.coreutils
              ])
              "--suffix"
              "PATH"
              ":"
              "/etc/profiles/per-user/${config.home.username}/bin:/run/current-system/sw/bin"
            ]
          else
            lib.escapeShellArgs [
              "--set-default"
              "MUTQ_HOST"
              cfg.host
            ]
        }
      '';
in
{
  options.desu.mutq = {
    server = lib.mkEnableOption "the mutq queue on this machine (instead of forwarding to `host`)";
    host = lib.mkOption {
      type = lib.types.str;
      default = "desu@desu";
      description = "SSH destination of the server that runs the queue.";
    };
    claudePackage = lib.mkOption {
      type = lib.types.package;
      description = "Claude Code, on the server.";
    };
    profiles = lib.mkOption {
      type = lib.types.listOf (lib.types.attrsOf lib.types.anything);
      default = [ ];
      description = ''
        Per-repository settings, first match wins (pkgs/mutq/src/profile.rs in blockgameentity/pkgs,
        docs/mutq.md): `repos` (`Owner/repo` or `Owner/*`), `dir`, extra
        cargo-mutants `args`, cargo `env`, a `container` to build and test in,
        and `services` (throwaway containers whose ports `env` can use as
        `{name}`).
      '';
    };
    jobs = lib.mkOption {
      type = lib.types.ints.positive;
      default = 4;
      description = ''
        cargo-mutants --jobs: mutants built and tested at once. Each has its own
        build directory, so this costs disk and memory as well as cores.
      '';
    };
  };

  config = lib.mkMerge [
    { home.packages = [ wrapped ]; }
    (lib.mkIf cfg.server {
      # One job at a time is enforced by the `mutq` group, which `mutq add`
      # creates.
      services.pueue.enable = true;
      # A fixed socket path. pueue puts it in $XDG_RUNTIME_DIR when that is
      # set (the daemon, under systemd) and in its data directory when not
      # (Tailscale SSH sessions do not set it), so client and daemon missed
      # each other.
      services.pueue.settings.shared.unix_socket_path = "${config.xdg.dataHome}/pueue/pueue.socket";
    })
  ];
}
