# Ghostty, the terminal on every machine with a display: the NixOS
# workstations (home/graphical.nix) and the Mac (home/darwin.nix). The Renai
# palette lives in home/theme.nix; the bar cursor and cursor_warp shader stay
# here. Font size and keybinds stay on defaults.
{
  programs.ghostty = {
    enable = true;
    settings = {
      cursor-style = "bar";
      custom-shader = [ "shaders/cursor_warp.glsl" ];
    };
    enableFishIntegration = true;
  };

  # Ghostty resolves `custom-shader` relative to its config directory, so the
  # shader has to live at ~/.config/ghostty/shaders/ rather than in the store.
  # macOS Ghostty reads ~/.config/ghostty too.
  xdg.configFile."ghostty/shaders/cursor_warp.glsl".source = ./files/ghostty/shaders/cursor_warp.glsl;
}
