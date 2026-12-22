# Home profile for machines with a graphical session (laptop, desktop).
# Imported by modules/graphical.nix; the server deliberately does not use it.
{
  lib,
  pkgs,
  ...
}: let
  # Title-bar buttons for client-side decorations; see gtk below.
  buttonLayout = "appmenu:minimize,maximize,close";
in {
  # Ghostty, Zed and the Claude Code settings are shared with the Mac
  # (home/darwin.nix).
  imports = [
    ./gui-theme.nix
    ./firefox.nix # policies and extensions (Linux workstations)
    ./ghostty.nix
    ./zed.nix
    ./claude-code.nix
  ];

  # GTK and Qt are dark on both workstations, regardless of what the session
  # reports. GTK 3 apps get adw-gtk3 (https://github.com/lassekongo83/adw-gtk3),
  # a port of libadwaita's look, so they match the libadwaita/GTK 4 apps; the
  # GTK 4 side needs no theme (HM leaves gtk4.theme null, so libadwaita is
  # untouched). `adw-gtk3-dark` is the name GTK 3 apps resolve; `colorScheme = "dark"`
  # additionally writes gtk-application-prefer-dark-theme (GTK 3 and 4) and GTK
  # 4's gtk-interface-color-scheme into ~/.config/gtk-*/settings.ini, and sets
  # org.gnome.desktop.interface color-scheme = prefer-dark in dconf. libadwaita
  # apps (nautilus, mission-center, satty, walker) read that through the settings
  # portal (xdg-desktop-portal-gtk serves it from this dconf key; see
  # modules/wayfire.nix). The dconf half needs programs.dconf.enable, set in
  # modules/graphical.nix.
  gtk = {
    enable = true;
    theme = {
      name = "adw-gtk3-dark";
      package = pkgs.adw-gtk3;
    };
    # No iconTheme on purpose: GTK's default (Adwaita, falling back to hicolor)
    # leaves every application's own icon alone. A full theme such as Paper
    # replaces Firefox/Ghostty with its own glyphs. The only icons Adwaita lacks
    # are ironbar's menu categories; modules/wayfire.nix adds just those.
    colorScheme = "dark";
    # Client-side title bars (GTK 3/4, libadwaita) show only the buttons named
    # here, and GTK's default outside GNOME is "appmenu:close". Wayfire's own
    # decorations have minimize/maximize, so match them. GTK 3 and 4 read the
    # settings.ini key; libadwaita apps get the dconf key below via the
    # settings portal, which overrides settings.ini when present.
    gtk3.extraConfig.gtk-decoration-layout = buttonLayout;
    gtk4.extraConfig.gtk-decoration-layout = buttonLayout;
  };
  dconf.settings."org/gnome/desktop/wm/preferences".button-layout = buttonLayout;
  dconf.settings."org/gnome/desktop/a11y/interface".high-contrast = false;

  # One cursor everywhere: writes ~/.icons/default (so anything asking for the
  # "default" theme gets Adwaita), GTK's cursor-theme setting and the XCURSOR_*
  # variables, matching modules/graphical.nix and [input] in wayfire.ini.
  home.pointerCursor = {
    enable = true;
    name = "Adwaita";
    package = pkgs.adwaita-icon-theme;
    size = 24;
    gtk.enable = true;
  };

  # Qt 5 and 6 use the explicit Renai palette in gui-theme.nix. Home Manager
  # exports QT_QPA_PLATFORMTHEME and QT_STYLE_OVERRIDE to the session and
  # systemd user services, so D-Bus-activated apps see the same colors.
  qt.enable = true;

  # gnome-keyring 50 does not recreate ~/.local/share/keyrings: with the
  # directory gone, every new keyring fails ("couldn't write to file ...
  # Default.keyring: No such file or directory") and apps cannot save secrets.
  # Recreate it at every login so pam_gnome_keyring can rebuild "login".
  systemd.user.tmpfiles.rules = [ "d %h/.local/share/keyrings 0700 - - -" ];

  # Applications used on both machines. Steam is absent on purpose: it is a
  # NixOS service (programs.steam.enable in modules/graphical.nix), not a package.
  home.packages = with pkgs; [
    claude-code # `claude`; unfree, allowed by name in modules/graphical.nix
    antigravity-cli # `agy`, Google Antigravity terminal agent; unfree, allowed by name in modules/graphical.nix
    codex # OpenAI's terminal coding agent
    t3code # web GUI for coding agents (Codex, Claude Code)
    libsecret # secret-tool: store/look up gnome-keyring entries from a shell
    seahorse # keyring frontend: create, unlock and inspect keyrings
    libreoffice # school
    # LibreOffice's wrapper adds share/hyphen and share/hunspell from every
    # profile in NIX_PROFILES to DICPATH, so dictionaries in the user profile
    # give Writer hyphenation and spellchecking for these locales.
    hyphenDicts.en_US
    hyphenDicts.da_DK
    hunspellDicts.en_US
    hunspellDicts.da_DK
    filezilla
    obsidian
    bitwarden-desktop
    celluloid
    desu.limusic # YouTube Music client; wraps the release AppImage (blockgameentity/pkgs)
    imhex
    signal-desktop
    teams-for-linux # school
    insomnia
    qbittorrent
    prismlauncher
    ayugram-desktop
    obs-studio
    ktailctl # tailscale GUI
    kalker # calculator (GUI, despite being listed with the CLI tools)
    qalculate-gtk
    # One package ships both czkawka_gui and czkawka_cli; kept here rather than in
    # the shared profile so the server does not pull a GTK closure for a CLI it
    # only needs on request.
    czkawka
    kdePackages.filelight # disk usage by folder
    bash-language-server
    nil
    clang-tools
  ];
}
