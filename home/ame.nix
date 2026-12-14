# The live wallpaper: ame (github:blockgameentity/ame, docs/ame.md) or the image slideshow
# (slideshow.sh + awww), one or the other: desu.wallpaper.engine.
{
  config,
  lib,
  osConfig,
  pkgs,
  ame,
  ...
}:
let
  cfg = config.desu.wallpaper;
  palette = import ../palette.nix;
  amePkg = ame.packages.${pkgs.stdenv.hostPlatform.system}.default;
  # On a PRIME offload laptop the loader must not even open the NVIDIA ICD,
  # or enumerating it wakes the sleeping dGPU.
  prime = osConfig.hardware.nvidia.prime.offload.enable or false;
in
{
  options.desu.wallpaper.engine = lib.mkOption {
    type = lib.types.enum [
      "ame"
      "slideshow"
    ];
    default = "ame";
    description = ''
      What draws the desktop background: "ame", the live moon-over-the-sea wallpaper,
      or "slideshow", resolution-exact images from desu's wallpapers/ folder.
    '';
  };

  config = lib.mkIf (cfg.engine == "ame") {
    home.packages = [ amePkg ];
    xdg.configFile."ame/config.toml".source = (pkgs.formats.toml { }).generate "ame.toml" {
      fps = 24;
      scale = 1.0;
      battery_scale = 0.5;
      intensity = 0.8;
      seed = 1;
      gpu = if prime then "integrated" else "auto";
      vulkan_drivers = if prime then "*radeon*" else "";
      # The real sun drawn into the night, in blush (palette constant).
      sun = true;
      palette = {
        inherit (palette)
          bg
          surface
          overlay
          border
          muted
          fg
          accent
          info
          ok
          warn
          ;
        surface_raised = palette.surfaceRaised;
        border_strong = palette.borderStrong;
        inherit (palette.tokens) keyword attribute constant;
        type = palette.tokens.type;
      };
      # The desk, for `ame render --output NAME`; the daemon reads positions
      # from Wayfire and sizes from EDID, size_mm here overrides EDID.
      output = {
        "DP-3" = { position = [ 0 0 ]; size = [ 1920 1080 ]; size_mm = [ 543.0 302.0 ]; };
        "DP-2" = { position = [ 1920 0 ]; size = [ 3440 1440 ]; size_mm = [ 800.0 335.0 ]; };
        "HDMI-A-2" = { position = [ 5360 0 ]; size = [ 1080 1920 ]; size_mm = [ 302.0 543.0 ]; };
      };
    };
  };
}
