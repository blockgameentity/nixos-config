# Home profile for the Wayfire session on both workstations. Imported by
# modules/wayfire.nix; the server does not use it.
#
# Everything referenced here comes from home/files/ verbatim, so the working
# config from the old install can be diffed instead of retyped. Adaptations made
# on import are listed in docs/wayfire.md ("What is in this branch").
{
  config,
  lib,
  osConfig,
  pkgs,
  ...
}:
let
  palette = import ../palette.nix;
  fill = import ../palette-fill.nix;
  # "#ff4d6d" 0.06 -> "rgba(255, 77, 109, 0.06)"
  rgba =
    hex: alpha:
    let
      ch = i: toString (lib.fromHexString (builtins.substring i 2 hex));
    in
    "rgba(${ch 1}, ${ch 3}, ${ch 5}, ${alpha})";
  ironbarColors = with palette; ''

    /* Generated from palette.nix by home/wayfire.nix. */
    :root {
        --bg:           ${rgba bg "0.82"};   /* bar glass */
        --bg-popup:     ${rgba overlay "0.97"};   /* popups: readable w/o blur */
        --pill:         ${rgba accent "0.06"};
        --pill-hover:   ${rgba accent "0.12"};
        --press:        ${rgba accent "0.20"};
        --pill-border:  ${rgba fg "0.08"};
        --track:        ${rgba fg "0.15"};
        --danger-hover: ${rgba error "0.25"};
        --shadow:       rgba(0, 0, 0, 0.45);
        --fg:           ${fg};
        --fg-dim:       ${muted};
        --accent:       ${accent};
        --accent-2:     ${info};
        --warn:         ${warn};
        --urgent:       ${error};
        --on-accent:    ${bg};
    }
  '';

  # Uploads to Zipline (home/files/zipline-upload.sh). screenshot.sh and the
  # Strata actions below share it; writeShellApplication adds strict mode and
  # shellchecks it at build time.
  ziplineUpload = pkgs.writeShellApplication {
    name = "zipline-upload";
    runtimeInputs = with pkgs; [ coreutils curl file jq libnotify wl-clipboard xdg-utils ];
    text = builtins.readFile ./files/zipline-upload.sh;
  };

  # Strata's right-click Actions: one entry per link lifetime. Zipline deletes
  # an expiring file itself. Keys follow Strata's strict action.toml schema
  # (docs/custom-actions.md in its source); `{paths}` hands every selected file
  # over as separate arguments, never through a shell.
  strataActions = lib.mapAttrs (id: { name, expires }: (pkgs.formats.toml { }).generate "${id}.toml" {
    schema_version = 1;
    inherit id name;
    description = "Uploads the selected files to Zipline and copies the links.";
    icon = "globe";
    enabled = true;
    menu = "submenu";
    when = {
      kinds = [ "file" ];
      min_items = 1;
    };
    run = {
      runtime = "command";
      program = "${ziplineUpload}/bin/zipline-upload";
      args = lib.optionals (expires != null) [ "--expires" expires ] ++ [ "{paths}" ];
      mode = "whole-selection";
      working_directory = "parent";
      confirm = false;
    };
  }) {
    zipline-permanent = { name = "Upload to Zipline (permanent)"; expires = null; };
    zipline-1d = { name = "Upload to Zipline (1 day)"; expires = "1d"; };
    zipline-7d = { name = "Upload to Zipline (1 week)"; expires = "7d"; };
    zipline-30d = { name = "Upload to Zipline (1 month)"; expires = "30d"; };
  };
in

{
  # The live wallpaper and its switch (desu.wallpaper.engine).
  imports = [ ./ame.nix ];

  # wayfire.ini is the source of truth in this repo. It is installed as a
  # read-only symlink into the store, which is deliberate: saving settings from
  # wcm will not persist, and that is the trade for having it version-controlled.
  xdg.configFile = {
    "wayfire.ini".text = builtins.replaceStrings [ "%WALLPAPER%" ] [
      (
        if config.desu.wallpaper.engine == "ame" then
          "wallpaper = ame"
        else
          "wallpaper = awww-daemon --quiet\nslideshow = ~/.config/wayfire-scripts/slideshow.sh"
      )
    ] (fill (builtins.readFile ./files/wayfire/wayfire.ini));

    # ironbar: config.toml holds the per-monitor split (the OLED autohides on
    # scroll only, for burn-in; the other two keep a permanent bar), style.css
    # carries the theming for both.
    "ironbar/config.toml".source = ./files/ironbar/config.toml;
    "ironbar/style.css".text = builtins.readFile ./files/ironbar/style.css + ironbarColors;

    # wayfire.ini refers to these as ~/.config/wayfire-scripts/<name>.sh, so the
    # installed path is kept identical to the old system. They are read-only
    # store symlinks; the exec bit comes from the mode git recorded.
    "wayfire-scripts/outputs.sh".source = ./files/wayfire/scripts/outputs.sh;
    "wayfire-scripts/clipboard.sh".source = ./files/wayfire/scripts/clipboard.sh;
    # The slideshow carries the palette for lutgen as placeholders, so it is
    # filled like wayfire.ini; .text loses the exec bit git recorded, hence
    # executable.
    "wayfire-scripts/slideshow.sh" = {
      text = fill (builtins.readFile ./files/wayfire/scripts/slideshow.sh);
      executable = true;
    };
    "wayfire-scripts/screenshot.sh".source = ./files/wayfire/scripts/screenshot.sh;
    # swaylock over each monitor's current wallpaper; see the script header.
    "wayfire-scripts/lock.sh".source = ./files/wayfire/scripts/lock.sh;
    # Per-machine swayidle policy (laptop vs desktop), see the script header.
    "wayfire-scripts/idle.sh".source = ./files/wayfire/scripts/idle.sh;
  };

  # The polkit authentication agent, as something the [autostart] line in
  # wayfire.ini can call by name. polkit_gnome installs the agent in libexec
  # ($out/libexec/polkit-gnome-authentication-agent-1), which is not on PATH and
  # not in systemd's user unit search path either, so a wrapper is the only form
  # that works from the ini.
  #
  # It runs as a child of the compositor on purpose, not as a systemd user unit:
  # a unit would inherit the user manager's environment, which may not have
  # WAYLAND_DISPLAY yet when [autostart] runs (the 0_env line pushes it into
  # systemd, asynchronously). The GTK agent needs a display at startup, so a unit
  # would either need a fragile ConditionEnvironment or fail silently.
  home.packages = [
    (pkgs.writeShellScriptBin "polkit-gnome-agent" ''
      exec ${pkgs.polkit_gnome}/libexec/polkit-gnome-authentication-agent-1
    '')
    ziplineUpload
  ];

  # graphical-session.target has RefuseManualStart=yes, so the old
  # `systemctl --user start graphical-session.target` in [autostart] always
  # failed - and xdg-desktop-portal (Requisite=graphical-session.target) with it:
  # no screencast, no portal file chooser, no Settings portal. A compositor
  # target that BindsTo it is the standard way in (Home Manager's sway/hyprland
  # modules do the same); the 0_env line in wayfire.ini starts it.
  systemd.user.targets.wayfire-session = {
    Unit = {
      Description = "Wayfire compositor session";
      Documentation = ["man:systemd.special(7)"];
      BindsTo = ["graphical-session.target"];
      Wants = ["graphical-session-pre.target"];
      After = ["graphical-session-pre.target"];
    };
  };

  # The display manager (Ly) starts the session through NixOS's session wrapper,
  # which sources /etc/profile and ~/.profile, not through a login shell. Without
  # this file Wayfire, and every app it launches, misses home.sessionVariables:
  # QT_QPA_PLATFORMTHEME/QT_STYLE_OVERRIDE (Dolphin came up light), the profile
  # QT_PLUGIN_PATH holding the adwaita style, EDITOR. Fish sources the same
  # script on its own, so terminals already had them.
  home.file.".profile".text = ''
    . "${config.home.profileDirectory}/etc/profile.d/hm-session-vars.sh"
  '';

  # Wallpapers are user state, not config: slideshow.sh reads them from the
  # wallpapers/ folder on desu's NFS share and caches recolored copies under
  # ~/.cache/renai-wallpapers.

  # Elephant (walker's backend) indexes .desktop files once at startup and
  # watches the directories it resolved then. A switch swaps the profile
  # symlinks to new store paths, so freshly installed apps never show up in
  # walker until elephant restarts. Running it as a user unit lets the switch
  # restart it: the X-Restart-Triggers change whenever the user or system
  # package set changes, and home-manager's sd-switch restarts changed units.
  # Walker reconnects on its own. Elephant needs no display, so the
  # WAYLAND_DISPLAY caveat above (polkit agent) does not apply.
  systemd.user.services.elephant = {
    Unit = {
      Description = "Elephant launcher backend (for walker)";
      PartOf = ["graphical-session.target"];
      After = ["graphical-session.target"];
      X-Restart-Triggers = ["${config.home.path}" "${osConfig.system.path}"];
    };
    Service = {
      ExecStart = "${pkgs.elephant}/bin/elephant";
      # The user manager's own PATH lacks the profiles, and elephant launches
      # apps and helper binaries through PATH; match a login shell's.
      Environment = "PATH=/run/wrappers/bin:/etc/profiles/per-user/${config.home.username}/bin:/run/current-system/sw/bin";
      Restart = "on-failure";
    };
    Install.WantedBy = ["wayfire-session.target"];
  };

  # Preserve application-added MIME handlers while replacing Dolphin's folder
  # association. The system file-manager D-Bus provider is modules/wayfire.nix.
  home.activation.strataIntegration = lib.hm.dag.entryAfter ["writeBoundary"] ''
    run ${pkgs.xdg-utils}/bin/xdg-mime default io.github.lgse.Strata.desktop inode/directory
  '';

  # Strata only loads actions from real files in real directories (symlinks are
  # refused), so they are copied rather than linked, and rewritten on every
  # activation. Editing them in Strata's settings is overwritten by the next one.
  home.activation.strataActions = lib.hm.dag.entryAfter ["writeBoundary"] (
    lib.concatStrings (lib.mapAttrsToList (id: manifest: ''
      run install -d -m 0700 ${config.xdg.configHome}/strata/actions/${id}
      run install -m 0600 ${manifest} ${config.xdg.configHome}/strata/actions/${id}/action.toml
    '') strataActions)
  );

  # desu's NFS shares pinned in Strata's sidebar (it keeps pins in GTK's
  # bookmarks file). Strata rewrites that file when a pin is added, removed or
  # renamed, so it cannot be a store link: a share this host mounts is added
  # when missing, and every other line is left as Strata wrote it.
  home.activation.strataServerPins = lib.hm.dag.entryAfter ["writeBoundary"] (
    let
      shares = lib.filter (s: osConfig.fileSystems ? ${s.path}) [
        { path = "/srv/bulk"; label = "Bulk"; } # modules/bulk-client.nix
        { path = "/mnt/desu"; label = "desu"; } # modules/nfs-clients.nix
      ];
    in ''
      f=${config.xdg.configHome}/gtk-3.0/bookmarks
      run install -d -m 0755 ${config.xdg.configHome}/gtk-3.0
    '' + lib.concatMapStrings (s: ''
      if ! grep -qsE '^file://${s.path}( |$)' "$f"; then
        run ${pkgs.bash}/bin/sh -c 'printf "%s\n" "$2" >> "$1"' _ "$f" "file://${s.path} ${s.label}"
      fi
    '') shares
  );
}
