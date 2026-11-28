# Renai integration for graphical applications. Toolkits use the shared palette
# so GTK, Qt, Firefox and custom Wayland surfaces agree on surfaces and accents.
{ config, lib, pkgs, ... }:
let
  p = import ../palette.nix;
  t = p.tokens;
  strip = value: builtins.substring 1 6 value;
  gtkCss = ''
    @define-color theme_bg_color ${p.surface};
    @define-color theme_fg_color ${p.fg};
    @define-color theme_base_color ${p.bg};
    @define-color theme_text_color ${p.fg};
    @define-color theme_selected_bg_color ${p.accent};
    @define-color theme_selected_fg_color ${p.bg};
    @define-color theme_unfocused_bg_color ${p.surface};
    @define-color theme_unfocused_fg_color ${p.fg};
    @define-color theme_unfocused_base_color ${p.bg};
    @define-color theme_unfocused_text_color ${p.fg};
    @define-color theme_unfocused_selected_bg_color ${p.selection};
    @define-color theme_unfocused_selected_fg_color ${p.fg};
    @define-color insensitive_bg_color ${p.surfaceRaised};
    @define-color insensitive_fg_color ${p.muted};
    @define-color borders ${p.border};
    @define-color unfocused_borders ${p.border};
    @define-color warning_color ${p.warn};
    @define-color error_color ${p.error};
    @define-color success_color ${p.ok};
    @define-color link_color ${p.info};
    @define-color link_visited_color ${t.keyword};

    @define-color window_bg_color ${p.surface};
    @define-color window_fg_color ${p.fg};
    @define-color view_bg_color ${p.bg};
    @define-color view_fg_color ${p.fg};
    @define-color headerbar_bg_color ${p.surface};
    @define-color headerbar_fg_color ${p.fg};
    @define-color headerbar_border_color ${p.border};
    @define-color headerbar_backdrop_color ${p.bg};
    @define-color headerbar_shade_color transparent;
    @define-color card_bg_color ${p.surfaceRaised};
    @define-color card_fg_color ${p.fg};
    @define-color card_shade_color ${p.border};
    @define-color dialog_bg_color ${p.overlay};
    @define-color dialog_fg_color ${p.fg};
    @define-color popover_bg_color ${p.overlay};
    @define-color popover_fg_color ${p.fg};
    @define-color sidebar_bg_color ${p.surface};
    @define-color sidebar_fg_color ${p.fg};
    @define-color sidebar_backdrop_color ${p.bg};
    @define-color sidebar_border_color ${p.border};
    @define-color secondary_sidebar_bg_color ${p.bg};
    @define-color secondary_sidebar_fg_color ${p.fg};
    @define-color secondary_sidebar_backdrop_color ${p.bg};
    @define-color secondary_sidebar_border_color ${p.border};
    @define-color accent_bg_color ${p.accent};
    @define-color accent_fg_color ${p.bg};
    @define-color accent_color ${p.accent};
    @define-color destructive_bg_color ${p.error};
    @define-color destructive_fg_color ${p.bg};
    @define-color destructive_color ${p.error};
    @define-color success_bg_color ${p.ok};
    @define-color success_fg_color ${p.bg};
    @define-color success_color ${p.ok};
    @define-color warning_bg_color ${p.warn};
    @define-color warning_fg_color ${p.bg};
    @define-color warning_color ${p.warn};
    @define-color error_bg_color ${p.error};
    @define-color error_fg_color ${p.bg};
    @define-color error_color ${p.error};

    window, .background { background-color: ${p.surface}; color: ${p.fg}; }
    window:backdrop, .background:backdrop { background-color: ${p.bg}; }
    textview, textview text, entry, spinbutton, treeview, iconview,
    .view, list, listview, columnview, gridview {
      background-color: ${p.bg}; color: ${p.fg};
    }
    headerbar, .titlebar, .toolbar, actionbar, searchbar, .app-notification {
      background-color: ${p.surface}; color: ${p.fg}; border-color: ${p.border};
    }
    popover, popover > contents, menu, .menu, .context-menu {
      background-color: ${p.overlay}; color: ${p.fg}; border-color: ${p.border};
    }
    button, .button, dropdown > button, menubutton > button {
      background-color: ${p.surfaceRaised}; color: ${p.fg}; border-color: ${p.border};
    }
    button:hover, .button:hover { background-color: ${p.selection}; }
    button:checked, button:active, .button:checked,
    .suggested-action, .suggested-action button {
      background-color: ${p.accent}; color: ${p.bg}; border-color: ${p.accent};
    }
    .destructive-action, .destructive-action button { background-color: ${p.error}; color: ${p.bg}; }
    button:disabled, entry:disabled, .view:disabled { color: ${p.muted}; background-color: ${p.surface}; }
    entry:focus, spinbutton:focus, .view:focus { border-color: ${p.accent}; }
    selection, *:selected { background-color: ${p.accent}; color: ${p.bg}; }
    link, *:link { color: ${p.info}; }
    link:visited, *:link:visited { color: ${t.keyword}; }
    separator { background-color: ${p.border}; }
    scrollbar slider { background-color: ${p.borderStrong}; border-radius: 8px; }
    scrollbar slider:hover { background-color: ${p.accent}; }
    switch { background-color: ${p.borderStrong}; }
    switch:checked { background-color: ${p.accent}; }
    switch slider { background-color: ${p.fgBright}; }
    checkbutton check, radiobutton radio { background-color: ${p.bg}; border-color: ${p.borderStrong}; }
    checkbutton check:checked, radiobutton radio:checked {
      background-color: ${p.accent}; color: ${p.bg}; border-color: ${p.accent};
    }
    progressbar progress { background-color: ${p.accent}; }
    progressbar trough, levelbar trough { background-color: ${p.surfaceRaised}; }
    levelbar block.filled { background-color: ${p.accent}; }
    scale trough { background-color: ${p.border}; }
    scale highlight { background-color: ${p.accent}; }
    scale slider { background-color: ${p.fg}; }
    tab { color: ${p.muted}; }
    tab:checked { color: ${p.accent}; background-color: ${p.selection}; }
    tooltip, tooltip.background { background-color: ${p.overlay}; color: ${p.fg}; border-color: ${p.borderStrong}; }
    .dim-label, .subtitle, .secondary { color: ${p.muted}; }
  '';

  # QPalette's 21 color roles in qt5ct/qt6ct file order.
  activeColors = [
    p.fg p.surfaceRaised p.fgBright p.borderStrong p.muted p.fg p.border
    p.fgBright p.fg p.bg p.surface p.border p.accent p.bg p.info t.keyword
    p.surfaceRaised p.bg p.fg p.surface p.muted p.accent
  ];
  inactiveColors = activeColors;
  disabledColors = [
    p.muted p.surface p.muted p.border p.borderStrong p.muted p.border
    p.muted p.muted p.bg p.surface p.border p.selection p.muted p.muted p.muted
    p.surface p.bg p.muted p.surface p.borderStrong p.border
  ];
  colors = list: builtins.concatStringsSep ", " (map (c: "#ff${strip c}") list);
  qtColorScheme = ''
    [ColorScheme]
    active_colors=${colors activeColors}
    disabled_colors=${colors disabledColors}
    inactive_colors=${colors inactiveColors}
  '';
  firefoxChrome = ''
    :root {
      --renai-bg: ${p.bg} !important;
      --renai-surface: ${p.surface} !important;
      --renai-raised: ${p.surfaceRaised} !important;
      --renai-overlay: ${p.overlay} !important;
      --renai-border: ${p.border} !important;
      --renai-fg: ${p.fg} !important;
      --renai-muted: ${p.muted} !important;
      --renai-accent: ${p.accent} !important;
      --renai-info: ${p.info} !important;
      --lwt-accent-color: var(--renai-fg) !important;
      --lwt-text-color: var(--renai-fg) !important;
      --toolbar-bgcolor: var(--renai-surface) !important;
      --toolbar-color: var(--renai-fg) !important;
      --toolbar-field-background-color: var(--renai-raised) !important;
      --toolbar-field-color: var(--renai-fg) !important;
      --toolbar-field-border-color: var(--renai-border) !important;
      --toolbar-field-focus-background-color: var(--renai-raised) !important;
      --toolbar-field-focus-color: var(--renai-fg) !important;
      --toolbar-field-focus-border-color: var(--renai-accent) !important;
      --toolbarbutton-icon-fill: var(--renai-fg) !important;
      --toolbarseparator-color: var(--renai-border) !important;
      --tabs-border-color: var(--renai-border) !important;
      --tab-selected-bgcolor: var(--renai-raised) !important;
      --tab-selected-textcolor: var(--renai-fg) !important;
      --tab-loading-fill: var(--renai-accent) !important;
      --button-background-color: var(--renai-raised) !important;
      --button-background-color-hover: var(--renai-overlay) !important;
      --button-background-color-active: var(--renai-border) !important;
      --button-text-color: var(--renai-fg) !important;
      --panel-background: var(--renai-overlay) !important;
      --panel-color: var(--renai-fg) !important;
      --panel-border-color: var(--renai-border) !important;
      --arrowpanel-background: var(--renai-overlay) !important;
      --arrowpanel-color: var(--renai-fg) !important;
      --arrowpanel-border-color: var(--renai-border) !important;
      --autocomplete-popup-background: var(--renai-overlay) !important;
      --autocomplete-popup-color: var(--renai-fg) !important;
      --autocomplete-popup-highlight-background: var(--renai-accent) !important;
      --autocomplete-popup-highlight-color: var(--renai-bg) !important;
      --urlbarView-highlight-background: var(--renai-accent) !important;
      --urlbarView-highlight-color: var(--renai-bg) !important;
      --urlbar-box-hover-bgcolor: var(--renai-raised) !important;
      --urlbar-box-hover-text-color: var(--renai-fg) !important;
      --urlbar-box-focus-bgcolor: var(--renai-raised) !important;
      --focus-outline-color: var(--renai-accent) !important;
      color-scheme: dark !important;
    }
    #navigator-toolbox { background: var(--renai-surface) !important; border-bottom: 1px solid var(--renai-border) !important; }
    #nav-bar, #PersonalToolbar, #TabsToolbar { background: var(--renai-surface) !important; color: var(--renai-fg) !important; }
    .tabbrowser-tab[selected] .tab-background { background: var(--renai-raised) !important; box-shadow: inset 0 2px var(--renai-accent) !important; }
    .tabbrowser-tab:hover:not([selected]) .tab-background { background: var(--renai-overlay) !important; }
    .tab-content:not([selected]) { color: var(--renai-muted) !important; }
    #urlbar-background, #searchbar { background: var(--renai-raised) !important; border-color: var(--renai-border) !important; color: var(--renai-fg) !important; }
    #urlbar[focused] > #urlbar-background, #searchbar:focus-within { border-color: var(--renai-accent) !important; }
    .urlbarView-row[selected] > .urlbarView-row-inner { background: var(--renai-selection, ${p.selection}) !important; }
    .urlbarView-url, .urlbarView-action, .urlbarView-row[type="tip"] .urlbarView-title { color: var(--renai-info) !important; }
    .urlbarView-favicon, .identity-box-button, .toolbarbutton-icon { color: var(--renai-fg) !important; }
    menupopup, panel { --panel-background: var(--renai-overlay) !important; --panel-color: var(--renai-fg) !important; }
    menuitem:hover, menu:hover { background: var(--renai-selection, ${p.selection}) !important; }
    .browserStack, browser[type="content-primary"] { background: var(--renai-bg) !important; }
    #sidebar-box, #sidebar { background: var(--renai-surface) !important; color: var(--renai-fg) !important; border-color: var(--renai-border) !important; }
    #sidebar-header { background: var(--renai-raised) !important; color: var(--renai-fg) !important; }
    * { scrollbar-color: var(--renai-border) var(--renai-bg) !important; }
  '';
  firefoxContent = ''
    @-moz-document url-prefix(about:), url-prefix(chrome://browser/content/) {
      :root {
        --in-content-page-background: ${p.bg} !important;
        --in-content-page-color: ${p.fg} !important;
        --in-content-box-background: ${p.surface} !important;
        --in-content-box-background-odd: ${p.surfaceRaised} !important;
        --in-content-box-border-color: ${p.border} !important;
        --in-content-text-color: ${p.fg} !important;
        --in-content-deemphasized-text: ${p.muted} !important;
        --in-content-primary-button-background: ${p.accent} !important;
        --in-content-primary-button-background-hover: ${t.constant} !important;
        --in-content-primary-button-text-color: ${p.bg} !important;
        --in-content-button-background: ${p.surfaceRaised} !important;
        --in-content-button-background-hover: ${p.overlay} !important;
        --in-content-button-text-color: ${p.fg} !important;
        --in-content-link-color: ${p.info} !important;
        --in-content-link-color-hover: ${t.function} !important;
        --in-content-link-color-active: ${t.function} !important;
        --in-content-link-color-visited: ${t.keyword} !important;
        --in-content-accent-color: ${p.accent} !important;
        --in-content-border-color: ${p.border} !important;
        --in-content-border-invalid: ${p.error} !important;
        --in-content-focus-outline-color: ${p.accent} !important;
        --in-content-table-background: ${p.surface} !important;
        --in-content-table-border-color: ${p.border} !important;
        --newtab-background-color: ${p.bg} !important;
        --newtab-text-primary-color: ${p.fg} !important;
        --newtab-text-secondary-color: ${p.muted} !important;
        --newtab-surface-color: ${p.surface} !important;
        --newtab-border-primary-color: ${p.border} !important;
        --newtab-button-primary-color: ${p.accent} !important;
        --newtab-button-primary-text-color: ${p.bg} !important;
        background-color: ${p.bg} !important;
        color: ${p.fg} !important;
        color-scheme: dark !important;
      }
      html, body { background: ${p.bg} !important; color: ${p.fg} !important; }
      a { color: ${p.info} !important; }
    }
  '';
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
  gtk.gtk3.extraCss = gtkCss;
  gtk.gtk4.extraCss = gtkCss;

  qt = {
    platformTheme.name = "qtct";
    style.name = "adwaita-dark";
    qt5ctSettings.Appearance = {
      custom_palette = true;
      color_scheme_path = "${config.xdg.configHome}/qt5ct/colors/renai.conf";
      standard_dialogs = "default";
      style = "adwaita-dark";
    };
    qt6ctSettings.Appearance = {
      custom_palette = true;
      color_scheme_path = "${config.xdg.configHome}/qt6ct/colors/renai.conf";
      standard_dialogs = "default";
      style = "adwaita-dark";
    };
  };
  xdg.configFile = {
    "qt5ct/colors/renai.conf".text = qtColorScheme;
    "qt6ct/colors/renai.conf".text = qtColorScheme;
  };

  programs.firefox = {
    enable = true;
    # Current Home Manager uses XDG_CONFIG_HOME/mozilla for managed profiles.
    configPath = ".mozilla/firefox";
    profiles.default = {
      id = 0;
      isDefault = true;
      settings = {
        # Never override webpage colors (1 = Never; 2 = Always enabled Firefox
        # High Contrast / forced-colors on every website). Only Firefox's own
        # chrome (`userChrome`) and `about:` pages (`userContent`) use the Renai skin.
        "browser.display.document_color_use" = 1;
        "browser.display.use_system_colors" = false;
        "ui.prefersContrast" = 0;
        "toolkit.legacyUserProfileCustomizations.stylesheets" = true;
        "browser.theme.toolbar-theme" = 0;
        "browser.theme.content-theme" = 0;
        "ui.systemUsesDarkTheme" = 1;
        "layout.css.prefers-color-scheme.content-override" = 0;
        "widget.content.allow-gtk-dark-theme" = true;
      };
      userChrome = firefoxChrome;
      userContent = firefoxContent;
    };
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

  programs.swaylock = {
    enable = true;
    package = null; # Use the PAM-integrated system package.
    settings = {
      color = strip p.bg;
      inside-color = strip p.surface;
      inside-clear-color = strip p.surfaceRaised;
      inside-ver-color = strip p.info;
      inside-wrong-color = strip p.error;
      line-color = strip p.border;
      line-clear-color = strip p.warn;
      line-ver-color = strip p.info;
      line-wrong-color = strip p.error;
      ring-color = strip p.borderStrong;
      ring-clear-color = strip p.warn;
      ring-ver-color = strip p.info;
      ring-wrong-color = strip p.error;
      key-hl-color = strip p.accent;
      bs-hl-color = strip p.error;
      separator-color = strip p.border;
      text-color = strip p.fg;
      text-clear-color = strip p.fg;
      text-ver-color = strip p.bg;
      text-wrong-color = strip p.bg;
      indicator-radius = 120;
      indicator-thickness = 8;
      font = "Inter";
      font-size = 24;
      show-failed-attempts = true;
      ignore-empty-password = true;
    };
  };

  programs.wlogout = {
    enable = true;
    package = pkgs.wlogout;
    style = ''
      window { background-color: rgba(12, 12, 12, 0.94); color: ${p.fg}; }
      button {
        background-color: ${p.surfaceRaised}; color: ${p.fg};
        border: 1px solid ${p.border}; border-radius: 12px;
        margin: 12px; box-shadow: none; text-shadow: none;
      }
      button:hover, button:focus { background-color: ${p.accent}; color: ${p.bg}; border-color: ${p.accent}; }
      button:active { background-color: ${p.selection}; color: ${p.accent}; }
      #lock { color: ${p.info}; }
      #suspend { color: ${t.keyword}; }
      #logout { color: ${p.warn}; }
      #reboot { color: ${p.warn}; }
      #shutdown { color: ${p.error}; }
    '';
  };

  xdg.configFile."swaync/style.css".text = ''
    * { font-family: "Inter", sans-serif; color: ${p.fg}; }
    .notification-row { outline: none; }
    .notification-row:focus, .notification-row:hover { background: transparent; }
    .notification {
      background: ${p.overlay}; border: 1px solid ${p.border};
      border-radius: 12px; margin: 6px; box-shadow: 0 8px 24px rgba(0,0,0,.45);
    }
    .notification-content { background: transparent; padding: 12px; }
    .summary { color: ${p.fgBright}; font-weight: 700; }
    .time, .body { color: ${p.muted}; }
    .close-button { background: ${p.surfaceRaised}; color: ${p.muted}; border-radius: 50%; }
    .close-button:hover { background: ${p.error}; color: ${p.bg}; }
    .control-center { background: ${p.surface}; border: 1px solid ${p.border}; border-radius: 12px; }
    .control-center-list { background: transparent; }
    .widget-title { color: ${p.fgBright}; margin: 8px; }
    .widget-title > button { background: ${p.surfaceRaised}; color: ${p.fg}; border: 1px solid ${p.border}; border-radius: 6px; }
    .widget-dnd > switch:checked { background: ${p.accent}; }
    .widget-volume trough { background: ${p.border}; }
    .widget-volume highlight { background: ${p.accent}; }
    .widget-volume slider { background: ${p.fg}; }
    .widget-buttons-grid > flowbox > flowboxchild > button {
      background: ${p.surfaceRaised}; color: ${p.fg}; border: 1px solid ${p.border}; border-radius: 8px;
    }
    .widget-buttons-grid > flowbox > flowboxchild > button:hover { background: ${p.selection}; border-color: ${p.accent}; }
    .widget-mpris { background: ${p.surfaceRaised}; border-radius: 10px; }
    .widget-mpris-player { background: transparent; }
    .widget-mpris-title { color: ${p.fgBright}; }
    .widget-mpris-subtitle { color: ${p.muted}; }
    .blank-window { background: transparent; }
    .floating-notifications { background: transparent; }
  '';

  xdg.configFile."walker/style.css".text = ''
    * { font-family: "Inter", sans-serif; color: ${p.fg}; }
    window, .window, #window { background: ${p.overlay}; color: ${p.fg}; }
    box, .box-wrapper { background: ${p.overlay}; }
    .input, entry {
      background: ${p.surfaceRaised}; color: ${p.fg};
      border: 1px solid ${p.borderStrong}; border-radius: 8px;
      caret-color: ${p.accent}; selection-background-color: ${p.accent}; selection-color: ${p.bg};
    }
    .input:focus, entry:focus { border-color: ${p.accent}; }
    .list, list, listview { background: ${p.overlay}; }
    .item, .item-box, row { background: transparent; color: ${p.fg}; border-radius: 8px; }
    .item:hover, .item-box:hover, row:hover, row:selected, .item.selected {
      background: ${p.selection}; color: ${p.fgBright};
    }
    .item.selected, row:selected { border-left: 3px solid ${p.accent}; }
    .item-text, .item-subtext, .sub { color: ${p.muted}; }
    .item.selected .item-text, row:selected .item-text { color: ${p.fg}; }
    .keybind, .activation-label { color: ${p.accent}; }
    scrollbar slider { background: ${p.borderStrong}; }
  '';

  home.sessionVariables = {
    # LibreOffice follows the same GTK palette rather than its light VCL theme.
    SAL_USE_VCLPLUGIN = "gtk3";
    MOZ_ENABLE_WAYLAND = "1";
  };

  # OBS has a real .ovt variant format. Reuse upstream's Yami widget geometry
  # and replace only its semantic palette, rather than trying to skin Qt from
  # an unsupported external stylesheet.
  xdg.configFile."obs-studio/themes/Renai.ovt".text = ''
    @OBSThemeMeta {
        name: 'Renai';
        id: 're.desu.Renai';
        extends: 'com.obsproject.Yami';
        author: 'Renai';
        dark: 'true';
    }

    @OBSThemeVars {
        --grey1: ${p.borderStrong};
        --grey2: #5c5c5c;
        --grey3: #484848;
        --grey4: ${p.border};
        --grey5: ${p.selection};
        --grey6: ${p.overlay};
        --grey7: ${p.surface};
        --grey8: ${p.bg};
        --white1: ${p.fgBright};
        --white2: ${p.fg};
        --white3: ${p.fg};
        --white4: ${p.muted};
        --white5: ${p.muted};
        --blue1: ${p.info};
        --blue2: ${p.info};
        --blue3: #477bb9;
        --blue4: #31598a;
        --blue5: #26456a;
        --blue6: #1b324e;
        --red1: ${p.error};
        --red2: ${p.error};
        --red3: #c94e4e;
        --red4: #9c3c3c;
        --red5: #762e2e;
        --red6: #502020;
        --pink1: ${p.accent};
        --pink2: ${p.accent};
        --pink3: #c93d58;
        --pink4: #9c3046;
        --pink5: #762435;
        --pink6: #501923;
        --purple1: ${t.keyword};
        --purple2: ${t.keyword};
        --purple3: #9569b8;
        --purple4: #765193;
        --purple5: #5b3d72;
        --purple6: #402b51;
        --green1: ${p.ok};
        --green2: ${p.ok};
        --green3: #48a66b;
        --green4: #397f52;
        --green5: #2b5f3e;
        --green6: #1d402a;
        --yellow1: ${p.warn};
        --yellow2: ${p.warn};
        --yellow3: #b49a3b;
        --yellow4: #8c782e;
        --yellow5: #695a22;
        --yellow6: #463c17;
        --primary: ${p.accent};
        --primary_light: ${t.constant};
        --primary_lighter: ${t.constant};
        --primary_dark: #c93d58;
        --primary_darker: #9c3046;
        --warning: ${p.warn};
        --danger: ${p.error};
        --text: ${p.fg};
        --text_light: ${p.fgBright};
        --text_muted: ${p.muted};
        --text_disabled: ${p.borderStrong};
        --text_inactive: ${p.muted};
        --bg_window: ${p.surface};
        --bg_base: ${p.bg};
        --bg_preview: ${p.bg};
        --border_color: ${p.border};
        --input_bg: ${p.surfaceRaised};
        --input_bg_hover: ${p.selection};
        --input_bg_focus: ${p.selection};
        --input_border: ${p.border};
        --input_border_hover: ${p.borderStrong};
        --input_border_focus: ${p.accent};
        --button_bg: ${p.surfaceRaised};
        --button_bg_hover: ${p.selection};
        --button_bg_down: ${p.border};
        --button_bg_disabled: ${p.surface};
        --button_border: ${p.border};
        --button_border_hover: ${p.accent};
        --button_border_focus: ${p.accent};
        --list_item_bg_selected: ${p.accent};
        --list_item_bg_hover: ${p.selection};
    }
  '';

  # SwayOSD reads GTK CSS from this exact per-user path.
  xdg.configFile."swayosd/style.css".text = ''
    window#osd {
      background: ${p.overlay}; color: ${p.fg};
      border: 1px solid ${p.border}; border-radius: 12px;
      padding: 16px 20px; box-shadow: 0 8px 24px rgba(0,0,0,.45);
    }
    #container { margin: 0; }
    image, label { color: ${p.fg}; }
    label { font-family: "Inter"; font-size: 14px; }
    progressbar { margin: 8px 0 0; }
    progressbar trough { min-height: 6px; border-radius: 3px; background: ${p.border}; }
    progressbar progress { min-height: 6px; border-radius: 3px; background: ${p.accent}; }
  '';

  # Strata deliberately ignores desktop GTK CSS. Its documented native theme
  # format carries the interface and code-preview palette; the optional CSS is
  # limited to chrome geometry and uses Strata's own semantic tokens.
  xdg.configFile."strata/themes/renai.toml".text = ''
    name = "Renai"
    background = "${p.bg}"
    surface = "${p.surface}"
    text = "${p.fg}"
    accent = "${p.accent}"
    danger = "${p.error}"
    muted = "${p.surfaceRaised}"
    highlight = "${p.selection}"
    border = "${p.border}"
    dim_text = "${p.muted}"
    syntax_keyword = "${t.keyword}"
    syntax_string = "${t.string}"
    syntax_constant = "${t.constant}"
    syntax_type = "${t.type}"
    syntax_preprocessor = "${t.attribute}"
  '';
  xdg.configFile."strata/style.css".text = ''
    .sidebar-shell {
      border-right: 1px solid alpha(@strata_border, 0.55);
      background: @strata_surface;
    }
    .sidebar-shell .sidebar-scroll,
    .sidebar-shell .sidebar-scroll viewport,
    .sidebar-shell .sidebar { background: transparent; }
    .window-controls button {
      min-width: 24px; min-height: 24px;
      border-radius: 6px; color: @strata_dim_text;
    }
    .window-controls button:hover {
      background: @strata_highlight; color: @strata_text;
    }
    .window-controls button.close:hover {
      background: @strata_accent; color: @strata_bg;
    }
    scrollbar slider { background: @strata_border; border-radius: 8px; }
    scrollbar slider:hover { background: @strata_accent; }
    selection { background: @strata_accent; color: @strata_bg; }
  '';

  # settings.toml stays writable for view state, bookmarks and shortcuts. Only
  # the two theme keys are updated; malformed/missing TOML is left untouched.
  home.activation.renaiStrataTheme = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    f="$HOME/.config/strata/settings.toml"
    if [ -f "$f" ]; then
      ${pkgs.python3}/bin/python3 - "$f" <<'PY'
import pathlib, re, sys
path = pathlib.Path(sys.argv[1])
text = path.read_text()
for key, value in (("mode", "theme"), ("theme", "renai")):
    line = f'{key} = "{value}"'
    if re.search(rf"(?m)^{key}\s*=", text):
        text = re.sub(rf'(?m)^{key}\s*=.*$', line, text, count=1)
    else:
        text = text.rstrip() + "\n" + line + "\n"
path.write_text(text)
PY
    fi
  '';

  # PrismLauncher's documented native theme: palette, log severity colors and
  # QSS all live in one directory under its data root.
  xdg.dataFile."PrismLauncher/themes/renai/theme.json".text = builtins.toJSON {
    name = "Renai";
    widgets = "Fusion";
    qssFilePath = "themeStyle.css";
    colors = {
      Window = p.surface;
      WindowText = p.fg;
      Base = p.bg;
      AlternateBase = p.surfaceRaised;
      ToolTipBase = p.overlay;
      ToolTipText = p.fg;
      Text = p.fg;
      Button = p.surfaceRaised;
      ButtonText = p.fg;
      BrightText = p.error;
      Link = p.info;
      Highlight = p.accent;
      HighlightedText = p.bg;
      fadeColor = p.surface;
      fadeAmount = 0.45;
    };
    logColors = {
      Message = p.fg;
      MessageHighlight = p.surfaceRaised;
      Launcher = t.attribute;
      LauncherHighlight = p.surfaceRaised;
      Debug = p.muted;
      DebugHighlight = p.surfaceRaised;
      Warning = p.warn;
      WarningHighlight = p.surfaceRaised;
      Error = p.error;
      ErrorHighlight = p.surfaceRaised;
      Fatal = p.error;
      FatalHighlight = p.selection;
    };
  };
  xdg.dataFile."PrismLauncher/themes/renai/themeStyle.css".text = ''
    QWidget { color: ${p.fg}; selection-background-color: ${p.accent}; selection-color: ${p.bg}; }
    QMainWindow, QDialog { background: ${p.surface}; }
    QPlainTextEdit, QTextEdit, QLineEdit, QSpinBox, QComboBox, QListView, QTreeView, QTableView {
      background: ${p.bg}; color: ${p.fg}; border: 1px solid ${p.border}; border-radius: 4px;
    }
    QLineEdit:focus, QComboBox:focus { border-color: ${p.accent}; }
    QPushButton, QToolButton {
      background: ${p.surfaceRaised}; color: ${p.fg};
      border: 1px solid ${p.border}; border-radius: 5px; padding: 5px 10px;
    }
    QPushButton:hover, QToolButton:hover { background: ${p.selection}; border-color: ${p.accent}; }
    QPushButton:pressed, QToolButton:pressed { background: ${p.accent}; color: ${p.bg}; }
    QPushButton:disabled, QToolButton:disabled { color: ${p.muted}; background: ${p.surface}; }
    QTabWidget::pane { border: 1px solid ${p.border}; background: ${p.bg}; }
    QTabBar::tab { background: ${p.surface}; color: ${p.muted}; padding: 7px 14px; }
    QTabBar::tab:selected { background: ${p.surfaceRaised}; color: ${p.fg}; border-bottom: 2px solid ${p.accent}; }
    QHeaderView::section { background: ${p.surfaceRaised}; color: ${p.muted}; border: none; padding: 5px; }
    QMenu, QMenuBar { background: ${p.overlay}; color: ${p.fg}; }
    QMenu::item:selected, QMenuBar::item:selected { background: ${p.selection}; }
    QToolTip { background: ${p.overlay}; color: ${p.fg}; border: 1px solid ${p.borderStrong}; padding: 4px; }
    QScrollBar:vertical { background: ${p.bg}; width: 12px; }
    QScrollBar::handle:vertical { background: ${p.borderStrong}; min-height: 24px; border-radius: 5px; }
    QScrollBar::handle:vertical:hover { background: ${p.accent}; }
    QScrollBar::add-line, QScrollBar::sub-line { height: 0; width: 0; }
    QCheckBox::indicator:checked, QRadioButton::indicator:checked { background: ${p.accent}; }
    QProgressBar { background: ${p.surfaceRaised}; border: 1px solid ${p.border}; text-align: center; }
    QProgressBar::chunk { background: ${p.accent}; }
  '';
  home.activation.renaiPrismTheme = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    f="$HOME/.local/share/PrismLauncher/prismlauncher.cfg"
    if [ -f "$f" ]; then
      ${pkgs.python3}/bin/python3 - "$f" <<'PY'
import configparser, sys
path = sys.argv[1]
c = configparser.ConfigParser(interpolation=None)
c.optionxform = str
c.read(path)
if not c.has_section("General"): c.add_section("General")
c.set("General", "ApplicationTheme", "renai")
with open(path, "w") as out: c.write(out)
PY
    fi
  '';

  xdg.configFile."satty/config.toml".text = ''
    [font]
    family = "Inter"
    style = "Regular"
    fallback = [ "Noto Sans", "Noto Color Emoji" ]

    [color-palette]
    palette = [
      "${p.accent}ff",
      "${p.error}ff",
      "${p.ok}ff",
      "${p.info}ff",
      "${p.warn}ff",
      "${t.keyword}ff",
      "${t.attribute}ff",
      "${p.fg}ff",
    ]
    custom = [
      "${p.accent}", "${p.error}", "${p.ok}", "${p.info}",
      "${p.warn}", "${t.keyword}", "${t.type}", "${t.attribute}",
    ]
  '';

  # KDE applications use their own color-scheme files even when Qt uses qtct.
  xdg.dataFile."color-schemes/Renai.colors".text = ''
    [ColorScheme]
    Name=Renai
    [Colors:Window]
    BackgroundNormal=20,20,20
    BackgroundAlternate=12,12,12
    ForegroundNormal=212,212,212
    ForegroundInactive=143,143,143
    ForegroundActive=255,77,109
    ForegroundLink=106,168,255
    ForegroundVisited=199,146,234
    ForegroundNegative=255,107,107
    ForegroundNeutral=232,197,71
    ForegroundPositive=95,211,141
    DecorationFocus=255,77,109
    DecorationHover=255,77,109
    [Colors:View]
    BackgroundNormal=12,12,12
    BackgroundAlternate=20,20,20
    ForegroundNormal=212,212,212
    ForegroundInactive=143,143,143
    ForegroundActive=255,77,109
    ForegroundLink=106,168,255
    ForegroundVisited=199,146,234
    ForegroundNegative=255,107,107
    ForegroundNeutral=232,197,71
    ForegroundPositive=95,211,141
    DecorationFocus=255,77,109
    DecorationHover=255,77,109
    [Colors:Button]
    BackgroundNormal=27,27,27
    BackgroundAlternate=34,34,34
    ForegroundNormal=212,212,212
    ForegroundInactive=143,143,143
    ForegroundActive=255,77,109
    ForegroundLink=106,168,255
    ForegroundVisited=199,146,234
    ForegroundNegative=255,107,107
    ForegroundNeutral=232,197,71
    ForegroundPositive=95,211,141
    DecorationFocus=255,77,109
    DecorationHover=255,77,109
    [Colors:Selection]
    BackgroundNormal=255,77,109
    BackgroundAlternate=199,61,88
    ForegroundNormal=12,12,12
    ForegroundInactive=34,34,34
    ForegroundActive=12,12,12
    ForegroundLink=12,12,12
    ForegroundVisited=12,12,12
    ForegroundNegative=255,107,107
    ForegroundNeutral=232,197,71
    ForegroundPositive=95,211,141
    DecorationFocus=255,77,109
    DecorationHover=255,77,109
    [Colors:Tooltip]
    BackgroundNormal=34,34,34
    BackgroundAlternate=27,27,27
    ForegroundNormal=212,212,212
    ForegroundInactive=143,143,143
    ForegroundActive=255,77,109
    ForegroundLink=106,168,255
    ForegroundVisited=199,146,234
    ForegroundNegative=255,107,107
    ForegroundNeutral=232,197,71
    ForegroundPositive=95,211,141
    DecorationFocus=255,77,109
    DecorationHover=255,77,109
    [Colors:Complementary]
    BackgroundNormal=34,34,34
    BackgroundAlternate=27,27,27
    ForegroundNormal=212,212,212
    ForegroundInactive=143,143,143
    ForegroundActive=255,77,109
    ForegroundLink=106,168,255
    ForegroundVisited=199,146,234
    DecorationFocus=255,77,109
    DecorationHover=255,77,109
    [WM]
    activeBackground=20,20,20
    activeForeground=212,212,212
    inactiveBackground=12,12,12
    inactiveForeground=143,143,143
  '';
  xdg.configFile."kdeglobals".text = lib.generators.toINI { } {
    General = {
      ColorScheme = "Renai";
      TerminalApplication = "ghostty --gtk-single-instance=false --working-directory=inherit";
    };
    KDE.widgetStyle = "adwaita-dark";
    "KFileDialog Settings" = {
      "Allow Expansion" = false;
      "Automatically select filename extension" = true;
      "Breadcrumb Navigation" = true;
      "Decoration position" = 2;
      "Show Full Path" = false;
      "Show Inline Previews" = true;
      "Show Preview" = false;
      "Show Speedbar" = true;
      "Show hidden files" = false;
      "Sort by" = "Name";
      "Sort directories first" = true;
      "Sort hidden files last" = false;
      "Sort reversed" = false;
      "Speedbar Width" = 155;
      "View Style" = "DetailTree";
    };
  };

  # LibreOffice's own appearance settings supplement GTK; document content is
  # left alone. Update only the appearance items in registrymodifications.xcu.
  home.activation.renaiLibreOfficeTheme = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    f="$HOME/.config/libreoffice/4/user/registrymodifications.xcu"
    if [ -f "$f" ]; then
      # Cosmetic: a failure leaves the file as LibreOffice wrote it, and must never
      # fail the whole home-manager activation. ElementTree has no prefix map in a
      # predicate, so attributes are matched by qualified name, not `@oor:path`.
      ${pkgs.python3}/bin/python3 - "$f" <<'PY' || echo "renaiLibreOfficeTheme: $f left unchanged" >&2
import os, sys, xml.etree.ElementTree as ET
path = sys.argv[1]
ns = "http://openoffice.org/2001/registry"
ET.register_namespace("oor", ns)
ET.register_namespace("xsi", "http://www.w3.org/2001/XMLSchema-instance")
tree = ET.parse(path)
root = tree.getroot()
A = "{" + ns + "}"
# Values such as oor:type="xs:string" name this prefix, which ElementTree cannot
# see as a use, so it would drop the declaration on write.
root.set("xmlns:xs", "http://www.w3.org/2001/XMLSchema")
def setting(item_path, name, value):
    for item in root.iter("item"):
        if item.get(A + "path") != item_path:
            continue
        for prop in item.iter("prop"):
            if prop.get(A + "name") == name:
                child = prop.find("value")
                if child is None:
                    child = ET.SubElement(prop, "value")
                child.text = str(value)
                return
    item = ET.SubElement(root, "item", {A + "path": item_path})
    prop = ET.SubElement(item, "prop", {A + "name": name, A + "op": "fuse"})
    ET.SubElement(prop, "value").text = str(value)
setting("/org.openoffice.Office.Common/Misc", "ApplicationTheme", 2)
setting("/org.openoffice.Office.Common/Misc", "UseSystemColorTheme", "false")
setting("/org.openoffice.Office.Common/Accessibility", "IsAutomaticFontColor", "true")
tmp = path + ".renai-tmp"
tree.write(tmp, encoding="UTF-8", xml_declaration=True)
os.replace(tmp, path)
PY
    fi
  '';

  xdg.dataFile."imhex/themes/renai.json".source = ./files/imhex/renai.json;

}
