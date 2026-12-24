{ config, pkgs, lib, ttml, spar, cheesetool, nixpkgs-unstable, ... }: {
  imports = [
    # ./hardware-configuration.nix is imported by mkHost in flake.nix, together
    # with ../../modules/base.nix (flakes + nh). Keep this file to what is true
    # about this machine only.
    ./local.nix
    ../../modules/edge.nix
    ../../modules/apps.nix
    ../../modules/bifrost.nix
    ../../modules/forgejo.nix
    ../../modules/backup.nix
    ../../modules/btrfs.nix
    ../../modules/storage.nix
    ../../modules/bulk.nix
    ../../modules/bulk-cloud.nix
    ../../modules/bulk-vault.nix
    ../../modules/hosting.nix
    ../../modules/nix-cache.nix
    ../../modules/nix-cache-client.nix
    ../../modules/monitoring.nix
    ../../modules/disks.nix
    ../../modules/lights-off.nix
    ../../modules/vaultwarden.nix
    ../../modules/hub-setup.nix
    ../../modules/memory.nix
    ../../modules/triage.nix
    ../../modules/deploy.nix
    ../../modules/fleet-recovery.nix
    ttml.nixosModules.default
    spar.nixosModules.default
    cheesetool.nixosModules.reseed
  ];
  networking.hostName = "desu";
  # Always full CPU speed: power saving is for laptops only.
  powerManagement.cpuFreqGovernor = "performance";
  desu.nixCacheClient.enable = true;
  # Pulls the deploy branch, and runs the gate that moves it (modules/deploy.nix).
  desu.deploy = {
    enable = true;
    gate = true;
  };
  networking.useDHCP = true;
  # Tailscale SSH handles OAuth; no OpenSSH daemon or SSH keys required.
  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ 22 ];
  time.timeZone = "Europe/Copenhagen";
  # Limine instead of systemd-boot. Limine reads kernels straight from /boot, so
  # maxGenerations only bounds how many menu entries are written; canTouchEfiVariables
  # stays true so the installer can own the UEFI Boot#### entry.
  boot.loader.limine = {
    enable = true;
    maxGenerations = 10;
  };
  boot.loader.efi.canTouchEfiVariables = true;
  # Come back without anyone walking to the machine. A kernel oops (2026-12-16:
  # a NULL call in the scheduler froze it until the power button) reboots after
  # 10 s; the crash log is kept in /var/lib/systemd/pstore. A freeze that never
  # gets as far as an oops is reset by the chipset's watchdog (iTCO), which
  # systemd must feed. intel_oc_wdt would otherwise claim /dev/watchdog0 first.
  boot.kernel.sysctl = {
    "kernel.panic" = 10;
    "kernel.panic_on_oops" = 1;
  };
  systemd.settings.Manager.RuntimeWatchdogSec = "60s";
  boot.blacklistedKernelModules = [ "intel_oc_wdt" ];
  # btrfs housekeeping for the subvolume layout in hardware-configuration.nix:
  # monthly scrub over every btrfs filesystem, weekly fstrim, and the boot
  # ordering flags for /nix and /var/log.
  desu.btrfs.enable = true;
  # A nested subvolume keeps active swap out of read-only root snapshots.
  desu.memory.swapFile = "/var/swap/swapfile";
  systemd.services.mkswap-var-swap-swapfile.preStart = ''
    if [ ! -e /var/swap ]; then
      ${pkgs.btrfs-progs}/bin/btrfs subvolume create /var/swap
    fi
    ${pkgs.btrfs-progs}/bin/btrfs subvolume show /var/swap >/dev/null
    chmod 0700 /var/swap
  '';
  # Retire the old swap only once the replacement is online. Leave the file
  # intact for rollback to a generation that uses /swap.
  systemd.services.retire-root-swap = {
    wantedBy = [ "multi-user.target" ];
    requires = [ "var-swap-swapfile.swap" ];
    after = [ "var-swap-swapfile.swap" ];
    before = [ "restic-backups-desu.service" ];
    serviceConfig.Type = "oneshot";
    script = ''
      if ${pkgs.gnugrep}/bin/grep -q '^/swap[[:space:]]' /proc/swaps; then
        ${pkgs.util-linux}/bin/swapoff /swap
      fi
    '';
  };
  # Sized for CI builds: a compile that would otherwise be OOM-killed
  # spills instead.
  desu.memory.swapSizeMiB = 32768;
  # The triage bot (GitHub App) on the GTX 1060: modules/triage.nix, docs/triage.md.
  desu.triage.enable = true;
  # Tailscale is enabled by modules/base.nix; the server adds its headless
  # enrollment key and --ssh (that is the only SSH path - no OpenSSH daemon).
  systemd.services.tailscaled.environment.TS_DEBUG_FIREWALL_MODE = "nftables";
  services.tailscale = {
    authKeyFile = "/var/lib/secrets/tailscale-auth-key";
    # No authKeyParameters: tailscale only parses `?ephemeral=…&preauthorized=…`
    # on OAuth client secrets (tskey-client-). On a plain tskey-auth- key the
    # suffix is sent verbatim and the login is rejected. Ephemeral/pre-approved
    # are properties of the auth key itself, chosen when it is generated.
    extraUpFlags = [ "--ssh" ];
  };
  # Logins come through Tailscale SSH. OpenSSH runs only for Nix builds from
  # the other machines: port 2222, tailnet only, the nix-ssh user alone
  # (modules/hub-builder.nix).
  # linger: the user manager runs from boot, not
  # only while somebody is logged in.
  users.users.desu = { isNormalUser = true; extraGroups = [ "wheel" ]; linger = true; };
  # local.nix supplies a local console/sudo password hash, not an SSH password.
  # ghostty.terminfo: the workstations run Ghostty (TERM=xterm-ghostty), which
  # tmux and other curses programs refuse to start under without its terminfo.
  environment.systemPackages = with pkgs; [ git curl jq ghostty.terminfo ];
  # Claude Code, used for interactive remote sessions (automated mutation
  # testing runs on worker). It is reached the only way this host is reached: Tailscale SSH,
  # then tmux so a session outlives the connection (`tmux new -As claude`).
  # Nothing listens on a port for it. cargo-mutants and nextest come with
  # home/rust.nix like on every host.
  #
  # The package comes from unstable: the stable channel's build trails far
  # behind, and Claude Code cannot update itself from the read-only store.
  # Log in once with `claude` (it prints a URL; paste the code back).
  #
  home-manager.users.${config.desu.primaryUser} = {
    imports = [ ../../home/claude-code.nix ];
    desu.hub.role = "hub";
    home.packages = [
        (import nixpkgs-unstable {
          inherit (pkgs.stdenv.hostPlatform) system;
          config.allowUnfreePredicate = pkg: lib.getName pkg == "claude-code";
        }).claude-code
    ];
    programs.tmux = {
      enable = true;
      mouse = true;
      historyLimit = 100000;
      escapeTime = 10;
      terminal = "tmux-256color";
    };
  };
  # Give interactive logins and user services lower weight than system services.
  systemd.slices."user-" = {
    overrideStrategy = "asDropin";
    sliceConfig = {
      CPUWeight = 20;
      IOWeight = 20;
    };
  };
  # cheesetool reseed node (relay-only Iroh endpoint; outbound connections only, so
  # no inbound port). State, including the identity key iroh-endpoint.key, is
  # /var/lib/cheesetool-reseed: restore the OLD key there before the first start or
  # every client orphans (docs/cheesetool-reseed.md). The operator dashboard/API
  # stays on loopback; reach it with `ssh -L 8080:127.0.0.1:8080` or Tailscale SSH.
  services.cheesetool-reseed = {
    enable = true;
    # The module's default builds against the host's pkgs (stable), whose bun is
    # too old for the UI's bun.lock (lockfileVersion 2). Use the flake's own
    # package, built against unstable like the other application flakes.
    package = cheesetool.packages.${pkgs.stdenv.hostPlatform.system}.cheesetool-reseed;
    http.address = "127.0.0.1:8080";
    # Operator API bearer token (openssl rand -hex 32), root-only; the unit fails
    # closed without it, like the other secrets in /var/lib/secrets.
    http.tokenFile = "/var/lib/secrets/cheesetool-reseed-token";
  };
  services.disposableRunners.enable = true;
  virtualisation.podman.enable = true;
  virtualisation.containers.containersConf.settings.network.firewall_driver = "nftables";
  # Containers on a podman network resolve each other through aardvark-dns on the
  # bridge's gateway (10.89.0.1:53 for `overleaf`). Netavark accepts that in its own
  # nft table, but since networking.nftables.enable the NixOS firewall is a separate
  # `inet nixos-fw` table with policy drop, and a packet must pass both: DNS from the
  # bridges was dropped, overleaf-mongo could not resolve its replica-set host `mongo`
  # ("not a member" of its own set), and Overleaf never started.
  networking.firewall.extraInputRules = ''
    iifname "podman*" meta l4proto { tcp, udp } th dport 53 accept comment "aardvark-dns on podman bridges"
  '';
  virtualisation.docker = {
    enable = true;
    autoPrune.enable = false; # Never prune application state automatically.
    daemon.settings = {
      firewall-backend = "nftables";
      features.userland-proxy = false;
      log-driver = "json-file";
      log-opts = { max-size = "10m"; max-file = "3"; };
    };
  };
  # firewall-backend = nftables makes dockerd run `nft`, which the module does
  # not put on the unit's PATH: without it docker (and Fluxer) fail to start.
  systemd.services.docker.path = [ pkgs.nftables ];
  system.stateVersion = "26.05";
}
