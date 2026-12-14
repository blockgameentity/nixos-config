# WSL host: NixOS as a WSL2 distribution on the Windows side of the desktop's
# dual boot. Imported by mkHost in flake.nix (nixosConfigurations.wsl). A
# terminal-only dev box: the shared shell/git/Rust profile plus Claude Code, no
# graphical session. Bootstrap: hosts/README.md, "WSL host".
{
  config,
  lib,
  pkgs,
  nixos-wsl,
  windowsApps,
  ...
}:
let
  user = config.desu.primaryUser;
in
{
  # hardware-configuration.nix (empty: WSL has no hardware) and
  # modules/base.nix are added by mkHost, not here.
  imports = [
    # WSL2 boot/init integration: replaces the bootloader, initrd and kernel
    # with WSL's, writes /etc/wsl.conf and creates the default user.
    nixos-wsl.nixosModules.default
    # Weekly store GC: the WSL disk is a VHDX that grows but never shrinks on
    # its own, so old generations cost real Windows disk space. The timer is
    # persistent, so a run missed while the distro was stopped happens at the
    # next start.
    ../../modules/maintenance.nix
  ];

  networking.hostName = "wsl";

  wsl = {
    enable = true;
    # The account WSL logs into. NixOS-WSL creates it (uid 1000, wheel); the
    # image ships with `nixos`, and the rename happens on the first rebuild -
    # follow the bootstrap steps, it must be `nixos-rebuild boot`, not switch.
    defaultUser = user;
    # Keep the Windows PATH out of $PATH. WSL still appends it, but NixOS-WSL
    # moves every /mnt/... entry into $WSLPATH instead: fish scans each PATH
    # directory for command completion, and a dozen Windows directories over
    # the 9p drvfs mount make every Tab press visibly slow (and `cargo`, `git`
    # or `node` could resolve to a Windows .exe). Interop itself stays on, so
    # Windows programs still run by full path, e.g.
    # `/mnt/c/Windows/explorer.exe .`.
    interop.includePath = false;
  };

  # Tailscale runs on Windows. WSL2's traffic leaves through the Windows host,
  # so the tailnet (routes and MagicDNS, via WSL's DNS proxy) is already
  # reachable from here. A second tailscaled inside WSL would register a
  # duplicate node and fight the Windows client over routes and DNS, so the
  # baseline's "every host runs Tailscale" does not apply to this one.
  services.tailscale.enable = lib.mkForce false;

  time.timeZone = "Europe/Copenhagen";

  # Same primary account as the other hosts; NixOS-WSL already makes it a
  # normal wheel user with uid 1000, which matches the `nixos` user it
  # replaces, so files created before the rename keep their owner.
  users.users.${user}.isNormalUser = true;
  # No account password and passwordless sudo (NixOS-WSL's default, made
  # explicit because the other workstations differ). A sudo password is no
  # boundary here: any Windows process running as this user can already
  # `wsl -u root`. NixOS-WSL also adds the user to nix's trusted-users
  # because of this.
  security.sudo.wheelNeedsPassword = false;

  # A loader at /lib64/ld-linux-x86-64.so.2 for generic Linux binaries: the
  # remote servers that VS Code and Zed download into WSL, and uv's
  # python-build-standalone interpreters (as on the workstations, see
  # modules/graphical.nix). The default library set covers them.
  programs.nix-ld.enable = true;

  # Claude Code, as on the workstations and the Mac. home/graphical.nix carries
  # the package there; this host has no graphical profile, so it is added here.
  nixpkgs.config.allowUnfreePredicate = pkg: builtins.elem (lib.getName pkg) [ "claude-code" ];
  home-manager.users.${user} = {
    # Rust comes with home/shared.nix (imported by modules/base.nix).
    # home/windows.nix copies the Windows-native configs (noctty/Ghostty, Zed,
    # git, ssh, PowerShell, Firefox, .wslconfig) into C:\Users\<user> on every
    # switch; see docs/windows.md.
    imports = [
      ../../home/claude-code.nix
      ../../home/windows.nix
    ];
    home.packages = [ pkgs.claude-code ];
    # Must match the distro name used at install (`--name NixOS` in the
    # bootstrap); noctty's default profile launches it by that name.
    desu.windows.enable = true;
    desu.windows.appsPackage = windowsApps;
  };

  # Every host in this repo keeps the same stateVersion; change it only for a
  # deliberate release upgrade.
  # No disks of its own to watch (WSL's virtual disk), and no SMART behind it.
  desu.hubFleet.disks = false;
  system.stateVersion = "26.05";
}
