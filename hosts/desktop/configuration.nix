# Desktop host. Imported by mkHost in flake.nix once the flake output for
# `desktop` is uncommented. Keep machine-specific policy here; shared defaults
# come from ../../modules/base.nix.
{ pkgs, ... }: {
  # hardware-configuration.nix and modules/base.nix are added by mkHost, not here.

  # Display, terminal emulator and font baseline shared with the laptop, the
  # desktop-only CUDA/NVIDIA/Unity layer, the CachyOS kernel from Chaotic-Nyx, and
  # the Wayfire session (modules/wayfire.nix). Wayfire lives on its own branch
  # until it has proven itself against Plasma; see docs/wayfire.md.
  imports = [
    ../../modules/graphical.nix
    ../../modules/desktop.nix
    ../../modules/wayfire.nix
    ../../modules/cachyos.nix
    ./cooling.nix
    ../../modules/lights-off.nix
    ../../modules/btrfs.nix
    ../../modules/memory.nix
    ../../modules/bulk-client.nix
    ../../modules/trusted-boot.nix
    ../../modules/nix-cache-client.nix
    ../../modules/vr.nix
    ../../modules/vr-performance.nix
  ];

  networking.hostName = "desktop";
  # Rootless podman, for scripts/publish-image.sh (builds the TTML and SPAR images and
  # pushes them to the private GHCR) and for the ExamWatcher `ew dev` stack. Not used
  # to run any system service on this machine.
  virtualisation.podman.enable = true;
  # `podman compose` is only a front end: it execs an external provider found on
  # $PATH (docker-compose, then podman-compose) and talks to it over the rootless
  # podman.socket. Without one, `ew dev` / `ew doctor` fail at the compose step.
  environment.systemPackages = [
    pkgs.docker-compose
    # Has its own Tor inside, on port 9150; independent of the service below.
    pkgs.tor-browser
  ];

  # Tor for everything else, as a SOCKS proxy on 127.0.0.1:9050 (client only, no
  # relay). Git takes it by itself for .onion addresses, such as our Forgejo's
  # (modules/forgejo.nix): `git clone http://ADDRESS.onion/OWNER/REPO`.
  services.tor = {
    enable = true;
    client.enable = true;
  };
  home-manager.users.desu.programs.git.settings."http \"http://*.onion\"".proxy =
    "socks5h://127.0.0.1:9050";

  # Grayscale antialiasing only. The main display (AW3425DW) is QD-OLED with a
  # triangular subpixel layout, so RGB subpixel rendering would add colour
  # fringes there; the right Acer is portrait (vertical subpixels) as well.
  fonts.fontconfig.subpixel.rgba = "none";
  # NetworkManager owns DHCP on ethernet and wifi. Its module forces
  # networking.useDHCP off, so that option is not set here; nm-applet in the
  # Wayfire [autostart] is the front end.
  networking.networkmanager.enable = true;

  # Intel Bluetooth (firmware from hardware.enableRedistributableFirmware).
  # blueman-applet in the Wayfire [autostart] is the front end; services.blueman
  # is enabled in modules/wayfire.nix.
  hardware.bluetooth = {
    enable = true;
    powerOnBoot = true;
  };

  time.timeZone = "Europe/Copenhagen";
  # Dual boot with Windows on this machine: Windows keeps the RTC in local time,
  # so writing UTC there would shift its clock by two hours every boot.
  time.hardwareClockInLocalTime = true;
  users.users.desu = {
    isNormalUser = true;
    extraGroups = [ "wheel" "networkmanager" "video" "render" ];
    # Password for sudo and the local greeter. Root-only file,
    # provisioned before the first boot; without it the account is locked and
    # sudo rejects every password. Generate it with `mkpasswd -m yescrypt`.
    hashedPasswordFile = "/var/lib/secrets/desu-password-hash";
  };

  # Only the server accepts remote logins, and only through Tailscale SSH.
  # OpenSSH runs here only for Nix builds from the other machines: port 2222,
  # tailnet only, the nix-ssh user alone (modules/hub-builder.nix).
  services.tailscale.extraUpFlags = [ ];
  # Limine instead of systemd-boot; kernels are read straight from /boot.
  boot.loader.limine = {
    enable = true;
    maxGenerations = 10;
    # Windows in the Limine menu. The ESP is shared, so boot() (the partition
    # Limine itself was loaded from) is where Windows Boot Manager lives too.
    extraEntries = ''
      /Windows
        protocol: efi_chainload
        path: boot():/EFI/Microsoft/Boot/bootmgfw.efi
    '';
  };
  boot.loader.efi.canTouchEfiVariables = true;
  # nix.desu.re: substitute from both caches, upload builds to the private
  # one (modules/nix-cache-client.nix; once: hub join).
  desu.nixCacheClient.enable = true;
  # desu's /srv/bulk (all the bulk disks as one folder) at /srv/bulk here,
  # over NFS (modules/bulk-client.nix).
  # Secure Boot + TPM2 unlock (modules/trusted-boot.nix; then `hub trusted-boot`).
  # No PIN: it stays at home, and Limine's enrolled config allows no boot-time
  # edits. Windows (chainloaded above) is Microsoft-signed, and Microsoft's keys
  # stay in the firmware. If Windows uses BitLocker with the TPM, have its
  # recovery key at hand: new Secure Boot keys change what it was sealed to.
  desu.trustedBoot.enable = true;
  # hub build: the 14700K compiles for the other machines too, at low
  # priority (modules/hub-fleet.nix; its token comes with `hub join`).
  desu.hubFleet.buildServer = true;
  # Keep this machine's own Nix builds local: the 28-thread 14700K (speed 1.0)
  # is much faster than desu or the 4-core DDR3 worker (speed 0.3), and Nix's
  # remote builder dispatch otherwise ships single derivations to the worker.
  # Desktop still advertises capacity and serves Nix builds to the other hosts.
  desu.hubBuilder.remote = false;
  # CachyOS kernels set CONFIG_EFI_VARS_PSTORE_DEFAULT_DISABLE=y; re-enable
  # EFI pstore so kernel oops/panic kmsg survives a hard reset and
  # systemd-pstore archives it into /var/lib/systemd/pstore on the next boot.
  boot.kernelParams = [ "efi_pstore.pstore_disable=0" ];
  # `hub wake desktop` from anywhere: desu sends the magic packet to this NIC
  # (its MAC is in modules/hub-nodes.nix). The BIOS must allow waking from
  # PCIe/LAN as well (ErP/deep sleep off).
  networking.interfaces.enp3s0.wakeOnLan = {
    enable = true;
    policy = [ "magic" ];
  };
  # btrfs housekeeping for the subvolume layout in hardware-configuration.nix.
  desu.btrfs.enable = true;
  # zswap + one swap file on / (modules/memory.nix). Generous: this machine
  # ran ~25 GiB of swap on the old install, and zswap keeps the hot part in RAM.
  desu.memory.swapSizeMiB = 65536;
  # Nothing in the session is killed for memory; see modules/memory.nix.
  desu.memory.protectSession = true;

  system.stateVersion = "26.05";
}
