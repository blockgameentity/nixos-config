# Home profile for macOS machines (modules/darwin.nix), on top of home/shared.nix.
# The Mac's counterpart of home/graphical.nix, kept to the laptop's setup: the
# same terminal, editor, CLI tools and applications, with a macOS equivalent
# only where the laptop's choice is Linux-only. Microsoft Office and Maple are
# the Mac's own additions and are installed outside Nix.
#
# Home Manager copies .app bundles into ~/Applications/Home Manager Apps
# (targets.darwin.copyApps, the default from stateVersion 25.11), where
# Spotlight and Launchpad find them. Apps that nixpkgs cannot provide for macOS
# are Homebrew casks in hosts/<name>/configuration.nix.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  home = config.home.homeDirectory;
  firefox = import ./firefox-renai.nix;
  userJs = pkgs.writeText "user.js" (
    lib.concatStrings (
      lib.mapAttrsToList (k: v: "user_pref(${builtins.toJSON k}, ${builtins.toJSON v});\n") firefox.settings
    )
  );
  userChrome = pkgs.writeText "userChrome.css" firefox.userChrome;
  userContent = pkgs.writeText "userContent.css" firefox.userContent;
in
{
  imports = [
    ./ghostty.nix
    ./zed.nix
    ./claude-code.nix
  ];

  # ghostty-bin is the upstream, signed macOS release repackaged; nixpkgs'
  # `ghostty` builds for Linux only. `macos-option-as-alt` stays at its default
  # (off) on purpose: the Danish layout types @ $ { [ | \ through Option.
  programs.ghostty.package = pkgs.ghostty-bin;

  # Homebrew goes on PATH *after* the Nix profiles, so the Nix copy of a tool
  # wins wherever both exist. ~/.local/bin holds self-installed tools (jcode).
  programs.fish.shellInit = ''
    fish_add_path --global --append --path /opt/homebrew/bin /opt/homebrew/sbin
    fish_add_path --global --prepend --path ${home}/.local/bin
  '';

  # The laptop's Renai Firefox skin (home/gui-theme.nix). Home Manager's
  # programs.firefox would replace profiles.ini and start an empty profile, so
  # the same preferences and CSS are written into every existing profile
  # instead; history, logins and extensions stay where they are.
  #
  # macOS's app-data protection blocks reading Firefox's folder unless the
  # terminal running the switch has Full Disk Access (System Settings > Privacy
  # & Security). Without it the theme is skipped with a warning, not fatal.
  home.activation.firefoxRenai = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    ff="${home}/Library/Application Support/Firefox"
    profiles="" rc=0
    if [ -e "$ff/profiles.ini" ]; then
      profiles="$(grep '^Path=' "$ff/profiles.ini" 2>/dev/null)" || rc=$?
    fi
    if [ "$rc" -ge 2 ]; then
      warnEcho "Cannot read $ff (macOS privacy protection); skipping the Firefox theme. Give your terminal Full Disk Access to apply it."
    elif [ -n "$profiles" ]; then
      printf '%s\n' "$profiles" | cut -d= -f2- | while IFS= read -r path; do
        case "$path" in /*) dir="$path" ;; *) dir="$ff/$path" ;; esac
        [ -d "$dir" ] || continue
        run mkdir -p "$dir/chrome"
        run install -m 644 ${userChrome} "$dir/chrome/userChrome.css"
        run install -m 644 ${userContent} "$dir/chrome/userContent.css"
        run install -m 644 ${userJs} "$dir/user.js"
      done
    fi
  '';

  home.packages = with pkgs; [
    # home/graphical.nix on the laptop, in the same order. Unfree ones are
    # allowed by name in modules/darwin.nix.
    claude-code
    antigravity-cli # `agy`
    codex
    t3code
    # libsecret/seahorse: the macOS Keychain. libreoffice and its dictionaries:
    # Microsoft Office.
    filezilla
    obsidian
    bitwarden-desktop
    iina # the laptop's celluloid: an mpv front end, native to macOS
    desu.limusic # YouTube Music client; the release .app (blockgameentity/pkgs)
    imhex
    signal-desktop
    # teams-for-linux: the microsoft-teams cask (with Office).
    insomnia
    qbittorrent
    # prismlauncher: the prismlauncher cask (nixpkgs' build crashes on macOS).
    ayugram-desktop
    # obs-studio and ktailctl: the obs and tailscale-app casks.
    kalker
    qalculate-qt # the laptop's qalculate-gtk, in its macOS-native toolkit
    czkawka
    bash-language-server
    nil
    clang-tools # clangd/clang-format only; `cc` stays Apple clang

    # programs.firefox on the laptop (home/gui-theme.nix); themed above.
    firefox-bin # Mozilla's signed build, repackaged
  ];
}
