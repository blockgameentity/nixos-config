# WayVR in the Renai colours, with our watch: a larger clock, and music buttons in
# place of the clocks of two other cities. See docs/vr.md.
{ config, lib, pkgs, ... }:
let
  p = import ../palette.nix;
  wayvr = pkgs.callPackage ../packages/wayvr { };
  configDir = "${config.xdg.configHome}/wayvr";

  # Patched from WayVR's own layout, so that an update that changes it fails the
  # build instead of leaving an outdated watch.
  theme = pkgs.runCommand "wayvr-theme-renai" { } ''
    install -D -m 644 ${wayvr.src}/wayvr/src/assets/gui/watch.xml $out/gui/watch.xml
    patch $out/gui/watch.xml < ${./files/wayvr/watch.patch}
    # WayVR looks for "@/…" among its own files, not in the theme: use full paths.
    substituteInPlace $out/gui/watch.xml \
      --replace-fail @playerctl@ ${lib.getExe pkgs.playerctl} \
      --replace-fail @icons@ $out/watch
    cp -r ${./files/wayvr/watch} $out/watch
  '';
in
{
  xdg.configFile."wayvr/theme".source = theme;
  xdg.configFile."wayvr/palettes/renai.json".text = builtins.toJSON {
    primary = p.accent;
    on_primary = p.bg;
    secondary = p.fg;
    on_secondary = p.bg;
    tertiary = p.ok;
    on_tertiary = p.bg;
    success = p.ok;
    on_success = p.bg;
    danger = p.error;
    on_danger = p.bg;
    background = p.surface;
    on_background = p.fg;
    background_variant = p.surfaceRaised;
    # Lighter than p.muted: icons and labels have to be readable in the headset.
    on_background_variant = p.code;
    background_contrast = p.overlay;
    on_background_contrast = p.fgBright;
    outline = p.border;
    shadow = "#000000";
    highlight = p.accent;
  };

  # WayVR keeps its settings in this file, which wins over all others and is
  # rewritten from the dashboard: only the palette is set here.
  home.activation.wayvrPalette = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    f=${configDir}/conf.d/zz-saved-config.json5
    run mkdir -p ${configDir}/conf.d
    if [ ! -e "$f" ]; then
      run ${pkgs.bash}/bin/sh -c 'echo "{ \"color_palette\": \"renai.json\" }" > "$1"' _ "$f"
    elif new=$(${lib.getExe pkgs.jq} '.color_palette = "renai.json"' "$f"); then
      run ${pkgs.bash}/bin/sh -c 'printf "%s\n" "$2" > "$1"' _ "$f" "$new"
    else
      echo "wayvrPalette: $f is not plain JSON, left alone"
    fi
  '';
}
