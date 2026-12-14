# MacBook Air (Apple Silicon), macOS, the corp-mandated workstation. Built by
# mkDarwin in flake.nix on top of modules/darwin.nix; see docs/macos.md for the
# bootstrap and day-to-day commands. Kept to hosts/laptop: same input feel,
# same battery policy, same "no inbound logins" stance, translated to what
# macOS offers. Microsoft Office and Maple are installed outside Nix.
#
# The machine keeps its own hostname (desus-MacBook-Air): this configuration is
# selected by name (`#macbook`, NH_DARWIN_FLAKE below), not by hostname.
{ ... }:
{
  # nix-darwin's own state version; bump only for a deliberate migration.
  system.stateVersion = 6;

  # Where this repository is checked out on the Mac. NH_DARWIN_FLAKE names the
  # configuration as well, so a plain `nh darwin switch` works from anywhere.
  programs.nh.flake = "/Users/desu/Desktop/nixos-config";
  environment.variables.NH_DARWIN_FLAKE = "/Users/desu/Desktop/nixos-config#macbook";

  # Not set here: time.timeZone (already Europe/Copenhagen, and nix-darwin
  # applies it through `systemsetup`, which wants Full Disk Access).

  # Input, matching [input] in home/files/wayfire/wayfire.ini on the laptop:
  # tap to click, no natural scrolling, 400 ms delay before key repeat. macOS
  # counts both repeat values in 15 ms ticks: 27 = 405 ms; 2 (the fastest the
  # Settings slider offers) = 30 ms, close to wayfire's 40/s.
  system.defaults = {
    trackpad.Clicking = true;
    NSGlobalDomain = {
      "com.apple.mouse.tapBehavior" = 1;
      "com.apple.swipescrolldirection" = false;
      InitialKeyRepeat = 27;
      KeyRepeat = 2;
    };
  };

  # Battery policy, as on the laptop (power-saver on battery, balanced on the
  # charger): Low Power Mode on battery only. macOS switches by itself on
  # plug/unplug, so no equivalent of power-source-sync is needed.
  system.activationScripts.postActivation.text = ''
    pmset -b lowpowermode 1
    pmset -c lowpowermode 0
    # The laptop's disk is LUKS; here it is FileVault, which macOS owns. Warn
    # rather than enable: turning it on prints a recovery key to keep.
    if ! fdesetup isactive >/dev/null; then
      echo "warning: FileVault is off; turn it on in System Settings > Privacy & Security" >&2
    fi
  '';

  # No remote logins here (the Linux machines take theirs through Tailscale
  # SSH); the ssh client is unaffected.
  # nix-darwin unloads the daemon with launchctl, without the Full Disk Access
  # `systemsetup` would need.
  services.openssh.enable = false;
  # The NixOS firewall is on by default on every host; this is macOS's.
  # Stealth mode drops pings and probes to closed ports instead of answering.
  networking.applicationFirewall = {
    enable = true;
    enableStealthMode = true;
  };

  # Homebrew only for the laptop's applications that nixpkgs cannot provide on
  # macOS: OBS and Steam have no macOS build there, Prism Launcher's fails to
  # build, Teams comes with Office
  # (teams-for-linux on the laptop), and the Tailscale app is the supported
  # macOS client (ktailctl plus services.tailscale on the laptop), whose network
  # extension macOS accepts only from the vendor-signed app in /Applications.
  # Everything else is Nix (home/darwin.nix).
  #
  # Updates stay manual (`brew upgrade`), so a rebuild never pulls new app
  # versions by surprise. `cleanup = "none"` for now, while Homebrew's own
  # Ghostty and Claude Code still run this terminal; see docs/macos.md.
  homebrew = {
    enable = true;
    onActivation = {
      autoUpdate = false;
      upgrade = false;
      cleanup = "none";
    };
    casks = [
      "microsoft-teams"
      "obs" # nixpkgs' obs-studio is Linux-only
      "prismlauncher" # nixpkgs' build segfaults in its Qt wrapper hook on macOS
      "steam" # nixpkgs' steam is a Linux FHS wrapper
      "tailscale-app"
    ];
  };
}
