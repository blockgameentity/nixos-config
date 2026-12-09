# Renai theme for Yapfast, generated from ../palette.nix and installed on every
# Home Manager activation. Takes the Yapfast package because home modules can't
# see flake inputs (see modules/graphical.nix).
#
# Yapfast only installs themes into its own content-addressed store
# (~/.local/share/yapfast/themes) via `yapfast theme install FOLDER`, and pins
# each theme id to the folder it came from. A Nix store path changes on every
# edit, so the package is first copied to a fixed folder; reinstalling the same
# files is a no-op. The theme is then chosen in layout.json, which Yapfast reads
# at start-up: restart a running Yapfast to see it.
yapfast:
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
      # Void (near-black) supplies any colour a later Yapfast adds.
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
        # and destructive actions always keep Yapfast's own red.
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

  themeDir = pkgs.writeTextDir "theme.json" (builtins.toJSON manifest);
  yapfastBin = lib.getExe' yapfast "yapfast";
  jq = lib.getExe pkgs.jq;
in
{
  home.packages = [ yapfast ];

  home.activation.yapfastRenaiTheme = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    src=${themeDir}
    dest="${config.xdg.dataHome}/yapfast-themes/renai"
    data="${config.xdg.dataHome}/yapfast"
    if ! ${pkgs.diffutils}/bin/diff -rq "$src" "$dest" >/dev/null 2>&1; then
      run rm -rf "$dest"
      run mkdir -p "$dest"
      run cp -r --no-preserve=mode "$src"/. "$dest"/
    fi
    run ${yapfastBin} theme install "$dest" \
      || warnEcho "Yapfast: installing the Renai theme failed"

    # Choose it, keeping whatever else layout.json holds.
    layout="$data/layout.json"
    want="installed:${id}"
    if [ ! -e "$layout" ]; then
      run mkdir -p "$data"
      if [ -z "''${DRY_RUN:-}" ]; then
        printf '{"theme": "%s"}\n' "$want" > "$layout"
      fi
    elif [ "$(${jq} -r '.theme // empty' "$layout")" != "$want" ]; then
      if [ -z "''${DRY_RUN:-}" ]; then
        ${jq} --arg t "$want" '.theme = $t' "$layout" > "$layout.hm-tmp" \
          && mv "$layout.hm-tmp" "$layout"
      fi
    fi
  '';
}
