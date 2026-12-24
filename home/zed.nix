# Zed with the Renai theme, on the NixOS workstations (home/graphical.nix) and
# the Mac (home/darwin.nix). Home Manager merges these keys into the existing
# settings.json (mutableUserSettings) instead of replacing it, so whatever Zed
# writes there itself - API keys, SSH hosts - stays local and out of this repo.
{ config, lib, pkgs, ... }:
let
  # Where Zed unpacks the extensions it downloads, below the home directory.
  zedExtensions =
    if pkgs.stdenv.hostPlatform.isDarwin then
      "Library/Application Support/Zed/extensions/installed"
    else
      ".local/share/zed/extensions/installed";
  p = import ../palette.nix;
  t = p.tokens;
  syntax = {
    keyword = { color = t.keyword; font_weight = 700; };
    "keyword.control" = { color = t.keyword; };
    type = { color = t.type; };
    "type.builtin" = { color = t.type; };
    function = { color = t.function; };
    "function.method" = { color = t.function; };
    "function.builtin" = { color = t.attribute; };
    property = { color = t.property; };
    variable = { color = p.fg; };
    "variable.special" = { color = t.constant; };
    constant = { color = t.constant; };
    boolean = { color = t.constant; };
    string = { color = t.string; };
    "string.escape" = { color = t.attribute; };
    number = { color = t.number; };
    comment = { color = t.comment; font_style = "italic"; };
    "comment.doc" = { color = t.comment; font_style = "italic"; };
    attribute = { color = t.attribute; };
    operator = { color = t.operator; };
    punctuation = { color = t.punctuation; };
    "punctuation.bracket" = { color = t.punctuation; };
    "punctuation.delimiter" = { color = t.punctuation; };
    constructor = { color = t.type; };
    enum = { color = t.type; };
    interface = { color = t.type; };
    struct = { color = t.type; };
    tag = { color = t.attribute; };
    link_text = { color = t.function; };
    link_uri = { color = p.info; font_style = "underline"; };
    embedded = { color = p.code; };
    title = { color = p.accent; font_weight = 700; };
    emphasis = { color = p.fg; font_style = "italic"; };
    "emphasis.strong" = { color = p.fgBright; font_weight = 700; };
    text = { color = p.fg; };
    predictive = { color = p.muted; font_style = "italic"; };
    primary = { color = p.accent; };
  };
in
{
  # Blood is not in Zed's extension list, so programs.zed-editor.extensions
  # cannot install it. Not on WSL (package = null, home/windows.nix): the Zed
  # there is the Windows one, which does not read this folder.
  home.file."${zedExtensions}/blood" = lib.mkIf (config.programs.zed-editor.package != null) {
    source = pkgs.callPackage ../packages/zed-blood.nix { };
  };

  programs.zed-editor = {
    enable = true;
    userSettings.theme = { mode = "dark"; dark = "Renai"; light = "Renai"; };
    themes.renai = {
      name = "Renai";
      author = "Renai";
      themes = [{
        name = "Renai";
        appearance = "dark";
        style = {
          "background.appearance" = "opaque";
          border = p.border;
          "border.variant" = p.borderStrong;
          "border.focused" = p.accent;
          "border.selected" = p.accent;
          "border.transparent" = "#00000000";
          "border.disabled" = p.surfaceRaised;
          "elevated_surface.background" = p.overlay;
          "surface.background" = p.surface;
          background = p.bg;
          "element.background" = p.surfaceRaised;
          "element.hover" = p.selection;
          "element.active" = p.border;
          "element.selected" = p.selection;
          "element.disabled" = p.surface;
          "drop_target.background" = p.selection;
          "ghost_element.background" = "#00000000";
          "ghost_element.hover" = p.selection;
          "ghost_element.active" = p.border;
          "ghost_element.selected" = p.selection;
          "ghost_element.disabled" = p.surface;
          text = p.fg;
          "text.muted" = p.muted;
          "text.placeholder" = p.borderStrong;
          "text.disabled" = p.borderStrong;
          "text.accent" = p.accent;
          icon = p.fg;
          "icon.muted" = p.muted;
          "icon.disabled" = p.borderStrong;
          "icon.placeholder" = p.muted;
          "icon.accent" = p.accent;
          "status_bar.background" = p.surface;
          "title_bar.background" = p.surface;
          "title_bar.inactive_background" = p.bg;
          "toolbar.background" = p.bg;
          "tab_bar.background" = p.surface;
          "tab.inactive_background" = p.surface;
          "tab.active_background" = p.surfaceRaised;
          "search.match_background" = p.warn;
          "panel.background" = p.surface;
          "panel.focused_border" = p.accent;
          "pane.focused_border" = p.accent;
          "scrollbar.thumb.background" = "${p.borderStrong}99";
          "scrollbar.thumb.hover_background" = p.accent;
          "scrollbar.thumb.border" = p.border;
          "scrollbar.track.background" = p.bg;
          "scrollbar.track.border" = p.border;
          "editor.foreground" = p.fg;
          "editor.background" = p.bg;
          "editor.gutter.background" = p.bg;
          "editor.subheader.background" = p.surface;
          "editor.active_line.background" = "${p.surface}cc";
          "editor.highlighted_line.background" = p.surfaceRaised;
          "editor.line_number" = p.muted;
          "editor.active_line_number" = p.accent;
          "editor.invisible" = p.borderStrong;
          "editor.wrap_guide" = p.surfaceRaised;
          "editor.active_wrap_guide" = p.borderStrong;
          "editor.document_highlight.read_background" = p.selection;
          "editor.document_highlight.write_background" = p.border;
          "terminal.background" = p.bg;
          "terminal.foreground" = p.fg;
          "terminal.bright_foreground" = p.fgBright;
          "terminal.dim_foreground" = p.muted;
          "terminal.ansi.black" = p.surface;
          "terminal.ansi.red" = p.error;
          "terminal.ansi.green" = p.ok;
          "terminal.ansi.yellow" = p.warn;
          "terminal.ansi.blue" = p.info;
          "terminal.ansi.magenta" = t.keyword;
          "terminal.ansi.cyan" = t.attribute;
          "terminal.ansi.white" = p.fg;
          "terminal.ansi.bright_black" = p.borderStrong;
          "terminal.ansi.bright_red" = p.error;
          "terminal.ansi.bright_green" = p.ok;
          "terminal.ansi.bright_yellow" = p.warn;
          "terminal.ansi.bright_blue" = p.info;
          "terminal.ansi.bright_magenta" = t.keyword;
          "terminal.ansi.bright_cyan" = t.attribute;
          "terminal.ansi.bright_white" = p.fgBright;
          "terminal.ansi.dim_black" = p.bg;
          "terminal.ansi.dim_red" = p.error;
          "terminal.ansi.dim_green" = p.ok;
          "terminal.ansi.dim_yellow" = p.warn;
          "terminal.ansi.dim_blue" = p.info;
          "terminal.ansi.dim_magenta" = t.keyword;
          "terminal.ansi.dim_cyan" = t.attribute;
          "terminal.ansi.dim_white" = p.muted;
          "link_text.hover" = p.info;
          "version_control.added" = p.ok;
          "version_control.modified" = p.warn;
          "version_control.deleted" = p.error;
          "version_control.conflict" = t.keyword;
          "version_control.ignored" = p.muted;
          conflict = t.keyword;
          "conflict.background" = p.selection;
          "conflict.border" = t.keyword;
          created = p.ok;
          "created.background" = p.surface;
          "created.border" = p.ok;
          deleted = p.error;
          "deleted.background" = p.surface;
          "deleted.border" = p.error;
          modified = p.warn;
          "modified.background" = p.surface;
          "modified.border" = p.warn;
          hidden = p.muted;
          "hidden.background" = p.surface;
          "hidden.border" = p.borderStrong;
          predictive = p.muted;
          "predictive.background" = p.surface;
          "predictive.border" = p.border;
          renamed = p.info;
          "renamed.background" = p.surface;
          "renamed.border" = p.info;
          info = p.info;
          "info.background" = p.surface;
          "info.border" = p.info;
          hint = p.ok;
          "hint.background" = p.surface;
          "hint.border" = p.ok;
          success = p.ok;
          "success.background" = p.surface;
          "success.border" = p.ok;
          warning = p.warn;
          "warning.background" = p.surface;
          "warning.border" = p.warn;
          error = p.error;
          "error.background" = p.surface;
          "error.border" = p.error;
          players = [];
          syntax = syntax;
        };
      }];
    };
  };
}
