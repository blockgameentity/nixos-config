# Baseline for every NixOS machine in this repo (server, laptop, desktop).
# Only host-independent plumbing belongs here. Anything that describes a
# particular machine - timezone, services, firewall, users, hardware - stays in
# hosts/<name>/configuration.nix so hosts cannot silently inherit each other's
# exposure.
{
  config,
  lib,
  pkgs,
  nixpkgs-nextest,
  lig,
  ren,
  renai,
  ame,
  ...
}:
let
  cfg = config.desu;
  palette = import ../palette.nix;
in
{
  # Every machine is part of the fleet (docs/hub.md): failure alerts, logs on
  # desu, metrics, disk health, hub build, Nix builds and weekly store GC.
  imports = [
    ./hub-fleet.nix
    ./hub-builder.nix
    ./maintenance.nix
  ];

  options.desu.primaryUser = lib.mkOption {
    type = lib.types.str;
    default = "desu";
    description = ''
      Account that owns the Home Manager profile (shell, prompt, git) on every
      host. Hosts that log in as somebody else override this and Home Manager
      follows, so there is one home profile rather than one per host.
    '';
  };

  config = {
    # Keep useful external dumps, skip expensive processing of oversized crashes.
    systemd.coredump.settings.Coredump = {
      Storage = "external";
      ProcessSizeMax = "512M";
      ExternalSizeMax = "512M";
      MaxUse = "2G";
    };

    nix.settings.experimental-features = [
      "nix-command"
      "flakes"
    ];

    # Danish keyboard, English language, Danish money.
    #
    # `earlySetup` pushes the keymap into stage 1, which is the part that
    # matters on the two encrypted hosts: without it the LUKS prompt would
    # still be a US layout while the rest of the system is Danish.
    console = {
      keyMap = "dk";
      earlySetup = true;
      # Renai on the virtual consoles. With earlySetup this goes out as vt.default_*
      # kernel parameters, so the initrd LUKS prompt and Ly (which draws on the
      # console) get it too. Color 0 is the console background, hence bg rather
      # than the terminal table's surface.
      colors = map (lib.removePrefix "#") ([ palette.bg ] ++ builtins.tail palette.ansi);
    };

    # The Limine menu in the same palette, instead of the NixOS wallpaper and
    # Limine's cyan title. Inert on hosts that do not boot with Limine.
    boot.loader.limine.style = lib.mkIf config.boot.loader.limine.enable (
      let
        rgb = lib.removePrefix "#";
        eight = cs: lib.concatMapStringsSep ";" rgb cs;
      in
      {
        wallpapers = [ ];
        backdrop = rgb palette.bg;
        interface = {
          branding = "renai";
          brandingColor = rgb palette.accent;
          helpColor = rgb palette.muted;
        };
        graphicalTerminal = {
          background = "00" + rgb palette.bg;
          foreground = rgb palette.fg;
          brightForeground = rgb palette.fgBright;
          palette = eight (lib.take 8 palette.ansi);
          brightPalette = eight (lib.drop 8 palette.ansi);
        };
      }
    );

    # Slow down password guessing at the console and over SSH. 3 s per failure
    # turns a four-letter password into days of typing instead of seconds; it is
    # a speed bump, not a substitute for a strong login password.
    security.pam.services.login.failDelay.enable = true;
    security.pam.services.sshd.failDelay.enable = true;

    i18n.defaultLocale = "en_US.UTF-8";
    i18n.extraLocaleSettings = {
      # Money as DKK (1.234,56 kr.) while everything else stays English.
      LC_MONETARY = "da_DK.UTF-8";
      # DD-MM-YYYY and 24-hour time. glibc da_DK is literally
      # `d_fmt "%d-%m-%Y"` + `t_fmt "%T"` + no AM/PM, which is the requested
      # format; the weekday/month names in date output become Danish, the
      # program's own text stays English. (en_GB would give 31//12//24,
      # en_DK ISO, nl_NL a two-digit year - da_DK is the only exact match.)
      LC_TIME = "da_DK.UTF-8";
      # Metric and A4 - identical in practice to any other EU locale.
      LC_MEASUREMENT = "da_DK.UTF-8";
      LC_PAPER = "da_DK.UTF-8";
      # LC_NUMERIC and LC_COLLATE stay English on purpose: a comma decimal
      # separator breaks more scripts than it fixes by hand, and en_US sorting
      # is what the rest of this repo assumes.
    };

    # nh is the rebuild/clean CLI used on every host. `flake` sets NH_FLAKE, so a
    # plain `nh os switch` (or `nh os boot`) targets this repository without
    # repeating the path. The repo is expected to be cloned at /etc/nixos:
    #   git clone git@github.com:blockgameentity/nixos-config.git /etc/nixos
    # Override per command with NH_OS_FLAKE, or per host if a machine keeps its
    # checkout elsewhere.
    programs.nh = {
      enable = true;
      flake = "/etc/nixos";
      # nh clean stays off: modules/maintenance.nix owns store GC, and enabling
      # both makes nh warn about conflicting collectors.
      clean.enable = false;
    };

    # Tailscale is a hard requirement on every host: the server relies on it for
    # SSH, and it is how the laptop/desktop reach each other and the server.
    # Host-specific bits (auth key, --ssh flag, tags) stay in hosts/<name>.
    services.tailscale = {
      enable = true;
      openFirewall = true;
    };

    # Interactive shell is fish on every host (home/shared.nix configures it).
    programs.fish.enable = true;
    users.users.${cfg.primaryUser}.shell = pkgs.fish;

    # Home Manager runs as a NixOS module: identical home config on every host,
    # with graphical-only pieces added by modules/graphical.nix.
    home-manager = {
      useGlobalPkgs = true;
      useUserPackages = true;
      extraSpecialArgs = { inherit nixpkgs-nextest lig ren renai ame; };
      # A pre-existing ~/.config/... file is moved aside instead of failing the
      # activation; delete the *.hm-backup copies once a host looks right.
      backupFileExtension = "hm-backup";
      users.${cfg.primaryUser} = {
        imports = [ ../home/shared.nix ];
        # nixos-unstable has entered 27.05pre, but Home Manager has not
        # branched for 27.05 yet. Keep the check on stable hosts, where both
        # inputs have matching release branches.
        home.enableNixpkgsReleaseCheck = lib.mkDefault (lib.versionOlder pkgs.lib.version "26.11");
      };
    };
  };
}
