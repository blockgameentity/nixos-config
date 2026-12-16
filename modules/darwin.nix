# Baseline for every nix-darwin (macOS) machine in this repo: the counterpart of
# modules/base.nix. Same Nix features, nh, fish login shell and universal Home
# Manager profile; what macOS owns itself (keyboard layout, firewall, disk
# encryption) is left to System Settings. Anything that describes one machine -
# Homebrew apps, the flake checkout, defaults - stays in
# hosts/<name>/configuration.nix.
{
  config,
  lib,
  pkgs,
  nixpkgs-nextest,
  lig,
  ren,
  renai,
  ...
}:
let
  cfg = config.desu;
  user = cfg.primaryUser;
  # A stable path across generations, listed in /etc/shells by environment.shells.
  fish = "/run/current-system/sw/bin/fish";
in
{
  options.desu.primaryUser = lib.mkOption {
    type = lib.types.str;
    default = "desu";
    description = ''
      The (pre-existing, admin) macOS account that owns the Home Manager profile
      and that user-level defaults and Homebrew apply to. Never add it to
      users.knownUsers: that hands account creation and deletion to nix-darwin.
    '';
  };

  config = {
    # Nix is Lix (install.lix.systems), managed from here: nix-darwin owns
    # /etc/nix/nix.conf and the daemon. The first switch refuses to overwrite
    # the installer's files; see docs/macos.md.
    nix.package = pkgs.lix;
    nix.settings.experimental-features = [
      "nix-command"
      "flakes"
    ];
    # Same retention as modules/maintenance.nix on the NixOS hosts. nix-darwin
    # runs both as root launchd jobs. `auto-optimise-store` stays off: it is
    # known to corrupt the store on macOS; the periodic optimiser is the safe form.
    nix.gc = {
      automatic = true;
      interval = [
        {
          Weekday = 0;
          Hour = 4;
          Minute = 0;
        }
      ];
      options = "--delete-older-than 30d";
    };
    nix.optimise.automatic = true;

    # nix-darwin applies user-level options (defaults, Homebrew) to this account.
    system.primaryUser = user;
    users.users.${user}.home = "/Users/${user}";

    # nh, as on NixOS: `nh darwin switch` calls sudo itself. Each host sets
    # programs.nh.flake to its checkout. nix.gc above owns store GC.
    programs.nh.enable = true;

    # Touch ID for sudo (darwin-rebuild and nh need root), also inside tmux and
    # zellij, which pam_reattach reconnects to the GUI session.
    security.pam.services.sudo_local = {
      touchIdAuth = true;
      reattach = true;
    };

    # fish is the login shell, as on every NixOS host. programs.fish puts the
    # Nix profiles on fish's PATH. nix-darwin only sets the shell of users in
    # users.knownUsers, which must not include the admin account, so set it
    # here, idempotently.
    programs.fish.enable = true;
    environment.shells = [ pkgs.fish ];
    system.activationScripts.postActivation.text = ''
      if [ "$(dscl . -read /Users/${user} UserShell | awk '{print $2}')" != ${fish} ]; then
        echo "setting the login shell of ${user} to ${fish}"
        dscl . -create /Users/${user} UserShell ${fish}
      fi
    '';

    # English language, Danish money, dates and units - the same split as
    # i18n.extraLocaleSettings in modules/base.nix. macOS has da_DK.UTF-8 in
    # /usr/share/locale. The GUI side comes from the system region (Denmark).
    environment.variables = {
      LANG = "en_US.UTF-8";
      LC_MONETARY = "da_DK.UTF-8";
      LC_TIME = "da_DK.UTF-8";
      LC_MEASUREMENT = "da_DK.UTF-8";
      LC_PAPER = "da_DK.UTF-8";
    };
    system.defaults.NSGlobalDomain = {
      AppleICUForce24HourTime = true;
      AppleMeasurementUnits = "Centimeters";
      AppleMetricUnits = 1;
      AppleTemperatureUnit = "Celsius";
    };

    # Unfree packages, allowed by name as on the laptop (modules/graphical.nix)
    # rather than flipping allowUnfree globally. The Mac's applications are in
    # home/darwin.nix.
    nixpkgs.config.allowUnfreePredicate =
      pkg:
      builtins.elem (lib.getName pkg) [
        "claude-code"
        "antigravity-cli"
        "obsidian"
        "firefox-bin"
        "firefox-bin-unwrapped"
      ];

    # Same fonts as modules/graphical.nix; macOS supplies emoji and wide
    # coverage itself. Installed under /Library/Fonts/Nix Fonts.
    fonts.packages = [
      pkgs.jetbrains-mono
      pkgs.nerd-fonts.jetbrains-mono
      pkgs.inter
    ];

    home-manager = {
      useGlobalPkgs = true;
      useUserPackages = true;
      extraSpecialArgs = { inherit nixpkgs-nextest lig ren renai; };
      # A pre-existing ~/.config/... file is moved aside instead of failing the
      # activation; delete the *.hm-backup copies once the Mac looks right.
      backupFileExtension = "hm-backup";
      users.${user} = {
        imports = [
          ../home/shared.nix
          ../home/darwin.nix
        ];
        # Same release check rule as modules/base.nix.
        home.enableNixpkgsReleaseCheck = lib.mkDefault (lib.versionOlder pkgs.lib.version "26.11");
      };
    };
  };
}
