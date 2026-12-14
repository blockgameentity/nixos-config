# Single source of truth for the Renai system theme. Values mirror Renai's
# default TUI palette in crates/renai-tui/src/view/theme/{palette,tokens}.rs.
rec {
  bg = "#0c0c0c";
  surface = "#141414";
  surfaceRaised = "#1b1b1b";
  overlay = "#222222";
  border = "#333333";
  borderStrong = "#707070";
  fg = "#d4d4d4";
  fgBright = "#f5f5f5";
  muted = "#8f8f8f";
  accent = "#ff4d6d";
  info = "#6aa8ff";
  ok = "#5fd38d";
  warn = "#e8c547";
  error = "#ff6b6b";
  selection = "#2e2e2e";
  code = "#c8c8c8";

  tokens = {
    keyword = "#c792ea";
    type = "#7fd4c1";
    function = "#82aaff";
    property = "#b4c2e0";
    constant = "#f7a8bc";
    string = "#a5d6a7";
    number = "#e8c547";
    comment = "#8c8c8c";
    attribute = "#5ccfe0";
    operator = "#9a9a9a";
    punctuation = "#868686";
  };

  # Derived, not new colors: the 16-color terminal table shared by Ghostty, the
  # Linux console (so the LUKS prompt and Ly too) and Limine's boot menu.
  ansi = [
    surface error ok warn info tokens.keyword tokens.attribute fg
    borderStrong error ok warn info tokens.keyword tokens.attribute fgBright
  ];
}
