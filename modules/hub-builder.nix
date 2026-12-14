# The worker builds Nix derivations for the other machines, and is woken for it.
#
# Nix's remote builds run as root (nix-daemon), which Tailscale SSH's browser
# check cannot serve, so the worker answers them with its own OpenSSH on port
# 2222, tailnet only, for one key and one forced command (nix.sshServe: the
# store protocol, nothing else). The private key is handed to clients by
# `hub join` (/var/lib/secrets/hub-builder.key); keys/hub-builder.pub is its
# public half. Before Nix connects, the ProxyCommand asks hub serve on desu to
# wake the worker (no SSH login needed for that) and waits until it is up.
#
# Every NixOS machine knows the builder (/etc/nix/hub-machines and the SSH
# entry); `useWorker` makes it a default builder. That is right for the
# laptop. The desktop and desu are faster than the old DDR3 box, and Nix
# offers each build to remote builders first, so there it stays opt-in:
#   nix build --builders @/etc/nix/hub-machines ...
# Nothing is configured while the worker's MAC (modules/hub-nodes.nix) is
# unknown, i.e. before it is installed.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.desu.hubBuilder;
  fleet = import ./hub-nodes.nix;
  worker = fleet.nodes.worker;
  workerKnown = worker.mac != null;
  isWorker = config.networking.hostName == "worker";
  port = 2222;
  key = "/var/lib/secrets/hub-builder.key";
  machine = "ssh-ng://nix-ssh@hub-worker x86_64-linux ${key} 4 1 big-parallel,benchmark - -";
  wake = pkgs.writeShellScript "hub-wake-worker" ''
    ${pkgs.curl}/bin/curl -fsS -o /dev/null --max-time 200 -X POST \
      '${fleet.services.serve}/wake/worker?timeout=180' >&2 || true
  '';
in
{
  options.desu.hubBuilder.useWorker = lib.mkOption {
    type = lib.types.bool;
    default = false;
    description = "Send this machine's Nix builds to the worker by default (woken for it).";
  };

  config = lib.mkMerge [
    (lib.mkIf isWorker {
      nix.sshServe = {
        enable = true;
        write = true;
        trusted = true;
        protocol = "ssh-ng";
        keys = [ (builtins.readFile ../keys/hub-builder.pub) ];
      };
      # OpenSSH gets a port of its own for the builder: Tailscale SSH owns 22
      # on the tailnet. 22 stays for the LAN access the install uses
      # (hosts/worker); while that is open, 2222 is open on the LAN too (key
      # only, and the key can do nothing but the store protocol).
      services.openssh = {
        enable = true;
        ports = [
          22
          port
        ];
      };
      networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ port ];
    })

    (lib.mkIf (workerKnown && !isWorker) {
      environment.etc."nix/hub-machines".text = machine + "\n";
      programs.ssh.extraConfig = ''
        Host hub-worker
          HostName worker.${fleet.tailnet}
          Port ${toString port}
          User nix-ssh
          IdentityFile ${key}
          IdentitiesOnly yes
          StrictHostKeyChecking accept-new
          ConnectTimeout 240
          ProxyCommand ${pkgs.bash}/bin/bash -c '${wake}; exec ${pkgs.netcat-openbsd}/bin/nc %h %p'
      '';
    })

    (lib.mkIf (workerKnown && !isWorker && cfg.useWorker) {
      nix.distributedBuilds = true;
      nix.settings = {
        builders = "@/etc/nix/hub-machines";
        # The worker fetches from the caches itself instead of through us.
        builders-use-substitutes = true;
      };
    })
  ];
}
