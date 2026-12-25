# Icebreak pins each theme ID to its source folder. Keep the path stable
# across rebuilds, even when the palette changes.
{ config, lib, pkgs, ... }:
let
  p = import ../palette.nix;
  id = "desu.renai";

  manifest = {
    theme_api = 1;
    inherit id;
    name = "Renai";
    version = "1.0.0";
    description = "Renai's neutral graphite palette with its rose accent.";
    authors = [ ];
    license = "CC0-1.0";
    source = "";
    preview = [ ];
    # Small, near-square corners, matching the rest of the Renai desktop.
    shape = {
      radii = { small = 0.5; medium = 1.5; large = 2.0; };
      actions.radius = 1.5;
      avatar.radius = 9.0;
      button.radius = 1.0;
      card.radius = 2.0;
      chip.radius = 1.5;
      code.radius = 0.5;
      composer.radius = 2.0;
      dialog.radius = 2.0;
      embed.radius = 0.5;
      field.radius = 1.0;
      menu.radius = 1.5;
      message.radius = 0.5;
      rail-icon.radius = 3.0;
      tile.radius = 2.0;
      tooltip.radius = 1.0;
    };
    spacing.density = "roomy";
    variants.dark = {
      # Void (near-black) supplies any colour a later Icebreak adds.
      base = "void";
      colours = {
        # Grounds: the rail and chat sit on Renai's base, the sidebar and panels
        # on its surface, raised parts one step up, menus on the overlay.
        rail = p.bg;
        chat = p.bg;
        stage = p.bg;
        sidebar = p.surface;
        panel = p.surface;
        embed = p.surface;
        code = p.surface;
        account = p.surfaceRaised;
        raised = p.surfaceRaised;
        actions = p.surfaceRaised;
        composer = p.surfaceRaised;
        field = p.surfaceRaised;
        menu = p.overlay;
        tooltip = p.overlay;
        sunken = "#080808";
        edge = "#070707";

        # States and lines.
        active = p.selection;
        hover = "#ffffff0d";
        row-hover = "#ffffff0a";
        line = p.border;
        outline = p.border;
        outline-chat = p.border;
        outline-field = p.border;
        reply-spine = p.border;
        button-default = p.overlay;
        button-default-hover = p.selection;
        overlay = "#ffffff";
        shimmer = "#ffffff10";
        avatar = p.borderStrong;

        # Text.
        text = p.fgBright;
        secondary = p.fg;
        muted = p.muted;
        faint = p.borderStrong;

        # Accent and signals. Danger colours can't be set by a package: warnings
        # and destructive actions always keep Icebreak's own red.
        accent = p.accent;
        accent-hover = "#ff6f88";
        accent-text = "#ff6f88";
        accent-soft = "${p.accent}26";
        on-accent = p.bg;
        live = p.ok;
        loud = p.warn;
        link = p.info;
      };
    };
  };

  theme = (pkgs.formats.toml { }).generate "renai-theme.toml" manifest;
  icebreak = pkgs.desu.icebreak;
  python = pkgs.python3.withPackages (ps: [ ps.tomlkit ]);
  selectTheme = pkgs.writeText "icebreak-select-theme.py" ''
    import sys
    from pathlib import Path
    from tempfile import NamedTemporaryFile

    import tomlkit

    layout = Path(sys.argv[1])
    prefs = tomlkit.parse(layout.read_text()) if layout.exists() else tomlkit.document()
    theme = "installed:${id}"
    if prefs.get("theme") != theme:
        prefs["theme"] = theme
        with NamedTemporaryFile("w", dir=layout.parent, delete=False) as tmp:
            tmp.write(tomlkit.dumps(prefs))
        Path(tmp.name).replace(layout)
  '';
in
{
  home.packages = [ icebreak ];

  home.activation.icebreakRenaiTheme = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    dest="${config.xdg.dataHome}/icebreak-themes/renai"
    data="${config.xdg.dataHome}/icebreak"
    # Leave first-launch migration to Icebreak. Creating the new data directory
    # here would hide an existing account on a machine that hasn't upgraded yet.
    if [ ! -e "$data" ] && [ -d "${config.xdg.dataHome}/yapfast" ]; then
      data="${config.xdg.dataHome}/yapfast"
    fi
    if ! ${pkgs.diffutils}/bin/cmp -s ${theme} "$dest/theme.toml"; then
      run ${pkgs.coreutils}/bin/install -Dm644 ${theme} "$dest/theme.toml"
    fi
    if run ${lib.getExe' icebreak "icebreak"} theme install "$dest" --data-dir "$data"; then
      run ${python}/bin/python3 ${selectTheme} "$data/layout.toml" \
        || warnEcho "Icebreak: selecting the Renai theme failed"
    else
      warnEcho "Icebreak: installing the Renai theme failed"
    fi
  '';
}
