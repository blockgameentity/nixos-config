# worker: the old DDR3 server (16 GB, old AMD), fused into the hub (docs/hub.md).
# It runs the mutq jobs desu hands it and sleeps the rest of the time:
# hub idle suspends it after 30 quiet minutes, desu wakes it with Wake-on-LAN
# when there is work. Stable channel, like desu.
#
# Installed from the desktop with nixos-anywhere (docs/hub.md, "Adding the
# worker"); disk.nix is its partitioning.
{
  config,
  lib,
  pkgs,
  nixpkgs-unstable,
  ...
}:
{
  imports = [
    ./disk.nix
    ../../modules/btrfs.nix
    ../../modules/memory.nix
    ../../modules/maintenance.nix
    ../../modules/hub-worker.nix
  ];
  networking.hostName = "worker";
  networking.useDHCP = true;
  time.timeZone = "Europe/Copenhagen";
  boot.loader.limine = {
    enable = true;
    maxGenerations = 10;
  };
  boot.loader.efi.canTouchEfiVariables = true;
  # The firmware announces a TPM2 (AMD fTPM) whose ACPI region is broken, so
  # tpm_crb never loads it and systemd waits 90 s for /dev/tpm0 on every
  # boot. Nothing here uses a TPM.
  boot.kernelParams = [ "systemd.tpm2_wait=false" ];
  systemd.tpm2.enable = false;
  boot.initrd.systemd.tpm2.enable = false;
  desu.btrfs.enable = true;
  desu.memory.swapSizeMiB = 16384;
  # hub build: an sccache-dist build server, woken for builds (modules/hub-fleet.nix).
  # It also builds Nix for the others: modules/hub-builder.nix, from base.nix.
  desu.hubFleet.buildServer = true;

  # Reached over Tailscale SSH, like desu (`tailscale up --ssh` once after the
  # install). No SSH on the LAN: OpenSSH listens only on 2222, tailnet only,
  # for Nix builds (modules/hub-builder.nix), and as a key-only fallback for
  # desu should Tailscale SSH misbehave. A reinstall goes through the
  # installer USB, which has its own root key.
  services.tailscale.extraUpFlags = [ "--ssh" ];
  services.openssh.settings = {
    PasswordAuthentication = false;
    KbdInteractiveAuthentication = false;
    PermitRootLogin = "no";
    # The Nix builds' user (modules/hub-builder.nix), and desu as the fallback.
    AllowUsers = [
      "nix-ssh"
      "desu"
    ];
  };

  # linger: the user manager runs from boot (queue jobs arrive over SSH, but
  # podman's user services want it).
  users.users.desu = {
    isNormalUser = true;
    extraGroups = [ "wheel" ];
    linger = true;
    # The same hash as the other machines, copied in at install.
    hashedPasswordFile = "/var/lib/secrets/desu-password-hash";
    openssh.authorizedKeys.keyFiles = [ ../../keys/desktop.pub ];
  };
  environment.systemPackages = with pkgs; [
    git
    curl
    jq
    ghostty.terminfo
  ];
  # Queue jobs whose profile builds in a container (docs/mutq.md).
  virtualisation.podman.enable = true;

  desu.hubWorker = {
    enable = true;
    # Its wired NIC (Realtek RTL8111, r8169); its MAC is in modules/hub-nodes.nix.
    wakeInterface = "enp2s0";
  };

  # The mutq jobs desu sends run in SSH sessions under user-1000.slice: the lowest
  # CPU and IO weight, so the Nix builds the worker does for the laptop come first.
  systemd.slices."user-" = {
    overrideStrategy = "asDropin";
    sliceConfig = {
      CPUWeight = 1;
      IOWeight = 1;
    };
  };
  # Runs the queue jobs the hub sends (home/hub.nix). Log in once with
  # `gh auth login` and `claude`, as on desu.
  home-manager.users.${config.desu.primaryUser} = {
    imports = [ ../../home/claude-code.nix ];
    desu.hub.role = "worker";
    desu.mutq = {
      profiles = import ../desu/mutq/examwatcher.nix;
      # 16 GB: two mutants building at once, not four.
      jobs = 2;
      claudePackage =
        (import nixpkgs-unstable {
          inherit (pkgs.stdenv.hostPlatform) system;
          config.allowUnfreePredicate = pkg: lib.getName pkg == "claude-code";
        }).claude-code;
    };
  };

  system.stateVersion = "26.05";
}
