# The Renai skin for Firefox: preferences plus userChrome/userContent CSS. Plain
# data, used by programs.firefox on the NixOS workstations (home/gui-theme.nix)
# and written into the existing profile on the Mac (home/darwin.nix).
let
  p = import ../palette.nix;
  t = p.tokens;
in
{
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
  userChrome = ''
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
  userContent = ''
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
}
