# Renai colors for terminal and TUI applications, shared by every host.
{ lib, pkgs, ... }:
let
  p = import ../palette.nix;
  t = p.tokens;
  # Fish treats an unquoted leading `#` as a comment, so hex colors must be
  # stripped of `#` when passed to `set -g fish_color_*`.
  hex = lib.removePrefix "#";
  yaziFlavor = pkgs.writeTextDir "flavor.toml" ''
    [manager]
    cwd = { fg = "${t.attribute}" }
    hovered = { fg = "${p.bg}", bg = "${p.accent}", bold = true }
    preview_hovered = { bg = "${p.surfaceRaised}" }
    find_keyword = { fg = "${p.bg}", bg = "${p.warn}", bold = true }
    find_position = { fg = "${p.accent}", bg = "${p.selection}", bold = true }
    marker_copied = { fg = "${p.ok}", bg = "${p.selection}" }
    marker_cut = { fg = "${p.error}", bg = "${p.selection}" }
    marker_selected = { fg = "${p.accent}", bg = "${p.selection}" }
    tab_active = { fg = "${p.bg}", bg = "${p.accent}", bold = true }
    tab_inactive = { fg = "${p.muted}", bg = "${p.surface}" }
    border_symbol = "│"
    border_style = { fg = "${p.border}" }

    [mode]
    normal_main = { fg = "${p.bg}", bg = "${p.accent}", bold = true }
    normal_alt = { fg = "${p.fg}", bg = "${p.surface}" }
    insert_main = { fg = "${p.bg}", bg = "${p.info}", bold = true }
    insert_alt = { fg = "${p.fg}", bg = "${p.surface}" }
    visual_main = { fg = "${p.bg}", bg = "${t.keyword}", bold = true }
    visual_alt = { fg = "${p.fg}", bg = "${p.surface}" }
    unset_main = { fg = "${p.bg}", bg = "${p.warn}", bold = true }
    unset_alt = { fg = "${p.fg}", bg = "${p.surface}" }

    [status]
    separator_open = ""
    separator_close = ""
    progress_label = { fg = "${p.fgBright}", bold = true }
    progress_normal = { fg = "${p.accent}", bg = "${p.surfaceRaised}" }
    progress_error = { fg = "${p.error}", bg = "${p.surfaceRaised}" }
    perm_type = { fg = "${p.info}" }
    perm_read = { fg = "${p.warn}" }
    perm_write = { fg = "${p.error}" }
    perm_exec = { fg = "${p.ok}" }
    perm_sep = { fg = "${p.borderStrong}" }

    [filetype]
    rules = [
      { mime = "image/*", fg = "${t.keyword}" },
      { mime = "video/*", fg = "${p.warn}" },
      { mime = "audio/*", fg = "${p.info}" },
      { mime = "application/zip", fg = "${p.accent}" },
      { name = "*", is = "orphan", fg = "${p.error}" },
      { name = "*", is = "exec", fg = "${p.ok}" },
      { name = "*", is = "dir", fg = "${p.info}", bold = true },
      { name = "*", is = "link", fg = "${t.attribute}" },
      { name = "*", fg = "${p.fg}" }
    ]

    [spot]
    border = { fg = "${p.border}" }
    title = { fg = "${p.accent}" }
    tbl_cell = { fg = "${p.info}" }
    tbl_col = { fg = "${p.fg}" }

    [notify]
    title_info = { fg = "${p.info}" }
    title_warn = { fg = "${p.warn}" }
    title_error = { fg = "${p.error}" }

    [pick]
    border = { fg = "${p.accent}" }
    active = { fg = "${p.accent}", bold = true }
    inactive = { fg = "${p.fg}" }

    [input]
    border = { fg = "${p.accent}" }
    title = { fg = "${p.fgBright}" }
    value = { fg = "${p.fg}" }
    selected = { bg = "${p.selection}" }

    [confirm]
    border = { fg = "${p.warn}" }
    title = { fg = "${p.fgBright}" }
    content = { fg = "${p.fg}" }
    list = { fg = "${p.fg}" }
    btn_yes = { bg = "${p.selection}", bold = true }
    btn_no = { fg = "${p.fg}" }

    [cmp]
    border = { fg = "${p.accent}" }
    active = { fg = "${p.bg}", bg = "${p.accent}", bold = true }
    inactive = { fg = "${p.fg}" }
    icon_file = ""
    icon_folder = ""
    icon_command = ""

    [tasks]
    border = { fg = "${p.info}" }
    title = { fg = "${p.info}" }
    hovered = { fg = "${p.bg}", bg = "${p.info}", bold = true }

    [which]
    mask = { bg = "${p.surface}" }
    cand = { fg = "${t.attribute}" }
    rest = { fg = "${p.muted}" }
    desc = { fg = "${p.fg}" }
    separator = "  "
    separator_style = { fg = "${p.borderStrong}" }

    [help]
    on = { fg = "${p.accent}" }
    run = { fg = "${t.attribute}" }
    desc = { fg = "${p.fg}" }
    hovered = { bg = "${p.selection}", bold = true }
    footer = { fg = "${p.muted}", bg = "${p.surface}" }

    [app]
    overall = { fg = "${p.fg}", bg = "${p.bg}" }
  '';
in
{
  # Applies wherever home/ghostty.nix enables Ghostty, the Mac included.
  programs.ghostty = {
    settings = {
      background = p.bg;
      foreground = p.fg;
      cursor-color = p.accent;
      cursor-text = p.bg;
      selection-background = p.selection;
      selection-foreground = p.fgBright;
      split-divider-color = p.border;
      unfocused-split-opacity = "0.85";
      window-padding-color = "background";
      palette = [
        "0=${p.surface}"
        "1=${p.error}"
        "2=${p.ok}"
        "3=${p.warn}"
        "4=${p.info}"
        "5=${t.keyword}"
        "6=${t.attribute}"
        "7=${p.fg}"
        "8=${p.borderStrong}"
        "9=${p.error}"
        "10=${p.ok}"
        "11=${p.warn}"
        "12=${p.info}"
        "13=${t.keyword}"
        "14=${t.attribute}"
        "15=${p.fgBright}"
      ];
    };
  };

  programs.fish.interactiveShellInit = ''
    set -g fish_color_normal ${hex p.fg}
    set -g fish_color_command ${hex p.info}
    set -g fish_color_keyword ${hex t.keyword}
    set -g fish_color_quote ${hex t.string}
    set -g fish_color_redirection ${hex t.attribute}
    set -g fish_color_end ${hex t.operator}
    set -g fish_color_error ${hex p.error}
    set -g fish_color_param ${hex p.fg}
    set -g fish_color_comment ${hex t.comment}
    set -g fish_color_selection --background=${hex p.selection}
    set -g fish_color_search_match --background=${hex p.selection}
    set -g fish_color_operator ${hex t.operator}
    set -g fish_color_escape ${hex t.constant}
    set -g fish_color_autosuggestion ${hex p.borderStrong}
    set -g fish_color_cancel ${hex p.error}
    set -g fish_pager_color_progress ${hex p.muted}
    set -g fish_pager_color_prefix ${hex p.accent}
    set -g fish_pager_color_completion ${hex p.fg}
    set -g fish_pager_color_description ${hex p.muted}
    set -g fish_pager_color_selected_background --background=${hex p.selection}
  '';

  programs.lig.settings = {
    ui = {
      border = "rounded";
      icons = "nerd";
    };
    colors = {
      bg = p.surface;
      fg = p.fg;
      selected_bg = p.selection;
      selected_fg = p.fgBright;
      description_fg = p.muted;
      selected_description_fg = p.fg;
      match_fg = p.accent;
      border_fg = p.borderStrong;
      border_bg = p.surface;
      scrollbar_fg = p.border;
      scrollbar_thumb = p.borderStrong;
      info_fg = p.muted;
    };
  };

  programs.fzf = {
    colors = {
      "bg" = p.bg;
      "bg+" = p.surfaceRaised;
      "fg" = p.fg;
      "fg+" = p.fgBright;
      "hl" = p.accent;
      "hl+" = p.accent;
      "info" = p.muted;
      "border" = p.border;
      "prompt" = p.accent;
      "pointer" = p.accent;
      "marker" = p.ok;
      "spinner" = p.info;
      "header" = p.muted;
      "gutter" = p.bg;
    };
    defaultOptions = [ "--border=rounded" "--info=inline-right" ];
  };

  programs.bat = {
    enable = true;
    config = {
      theme = "renai";
      style = "numbers,changes,header";
    };
  };
  xdg.configFile."bat/themes/renai.tmTheme".text = ''
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0"><dict>
      <key>name</key><string>Renai</string>
      <key>settings</key><array>
        <dict><key>settings</key><dict>
          <key>background</key><string>${p.bg}</string>
          <key>foreground</key><string>${p.fg}</string>
          <key>caret</key><string>${p.accent}</string>
          <key>lineHighlight</key><string>${p.surfaceRaised}</string>
          <key>selection</key><string>${p.selection}</string>
          <key>invisibles</key><string>${p.borderStrong}</string>
          <key>gutter</key><string>${p.bg}</string>
          <key>gutterForeground</key><string>${p.muted}</string>
        </dict></dict>
        <dict><key>scope</key><string>comment</string><key>settings</key><dict><key>foreground</key><string>${t.comment}</string><key>fontStyle</key><string>italic</string></dict></dict>
        <dict><key>scope</key><string>keyword, storage, modifier</string><key>settings</key><dict><key>foreground</key><string>${t.keyword}</string></dict></dict>
        <dict><key>scope</key><string>entity.name.type, entity.other.inherited-class, support.type, support.class</string><key>settings</key><dict><key>foreground</key><string>${t.type}</string></dict></dict>
        <dict><key>scope</key><string>entity.name.function, support.function, meta.function-call</string><key>settings</key><dict><key>foreground</key><string>${t.function}</string></dict></dict>
        <dict><key>scope</key><string>variable.other.member, variable.other.property, support.variable, meta.object-literal.key</string><key>settings</key><dict><key>foreground</key><string>${t.property}</string></dict></dict>
        <dict><key>scope</key><string>constant.language, constant.other</string><key>settings</key><dict><key>foreground</key><string>${t.constant}</string></dict></dict>
        <dict><key>scope</key><string>string, punctuation.definition.string</string><key>settings</key><dict><key>foreground</key><string>${t.string}</string></dict></dict>
        <dict><key>scope</key><string>constant.numeric</string><key>settings</key><dict><key>foreground</key><string>${t.number}</string></dict></dict>
        <dict><key>scope</key><string>entity.name.tag, entity.other.attribute-name, meta.annotation, storage.modifier.attribute</string><key>settings</key><dict><key>foreground</key><string>${t.attribute}</string></dict></dict>
        <dict><key>scope</key><string>keyword.operator</string><key>settings</key><dict><key>foreground</key><string>${t.operator}</string></dict></dict>
        <dict><key>scope</key><string>punctuation, meta.brace, meta.delimiter</string><key>settings</key><dict><key>foreground</key><string>${t.punctuation}</string></dict></dict>
        <dict><key>scope</key><string>markup.deleted</string><key>settings</key><dict><key>foreground</key><string>${p.error}</string></dict></dict>
        <dict><key>scope</key><string>markup.inserted</string><key>settings</key><dict><key>foreground</key><string>${p.ok}</string></dict></dict>
        <dict><key>scope</key><string>markup.changed</string><key>settings</key><dict><key>foreground</key><string>${p.warn}</string></dict></dict>
        <dict><key>scope</key><string>markup.heading</string><key>settings</key><dict><key>foreground</key><string>${p.accent}</string><key>fontStyle</key><string>bold</string></dict></dict>
        <dict><key>scope</key><string>markup.raw, markup.inline</string><key>settings</key><dict><key>foreground</key><string>${p.code}</string></dict></dict>
      </array>
    </dict></plist>
  '';

  programs.delta.options = {
    syntax-theme = "renai";
    dark = true;
    line-numbers-left-style = p.muted;
    line-numbers-right-style = p.muted;
    line-numbers-minus-style = "${p.error} ${p.surface}";
    line-numbers-plus-style = "${p.ok} ${p.surface}";
    line-numbers-zero-style = p.muted;
    minus-style = "syntax ${p.surface}";
    minus-emph-style = "syntax ${p.border}";
    plus-style = "syntax ${p.surface}";
    plus-emph-style = "syntax ${p.border}";
    file-style = "${p.fgBright} bold";
    file-decoration-style = "${p.accent} ul";
    hunk-header-style = "${t.function} bold";
    hunk-header-decoration-style = "${p.border} box";
  };

  programs.lazygit.settings.gui = {
    theme = {
      activeBorderColor = [ p.accent "bold" ];
      inactiveBorderColor = [ p.borderStrong ];
      searchingActiveBorderColor = [ p.warn "bold" ];
      optionsTextColor = [ p.info ];
      selectedLineBgColor = [ p.selection ];
      inactiveViewSelectedLineBgColor = [ p.surfaceRaised ];
      cherryPickedCommitFgColor = [ p.info ];
      cherryPickedCommitBgColor = [ p.selection ];
      markedBaseCommitFgColor = [ p.warn ];
      markedBaseCommitBgColor = [ p.selection ];
      unstagedChangesColor = [ p.error ];
      defaultFgColor = [ p.fg ];
    };
    authorColors."*" = t.function;
  };

  programs.btop = {
    settings = {
      color_theme = "renai";
      theme_background = false;
    };
  };
  xdg.configFile."btop/themes/renai.theme".text = ''
    theme[main_bg]="${p.bg}"
    theme[main_fg]="${p.fg}"
    theme[title]="${p.fgBright}"
    theme[hi_fg]="${p.accent}"
    theme[selected_bg]="${p.selection}"
    theme[selected_fg]="${p.accent}"
    theme[inactive_fg]="${p.muted}"
    theme[graph_text]="${p.fg}"
    theme[meter_bg]="${p.surfaceRaised}"
    theme[proc_misc]="${t.attribute}"
    theme[cpu_box]="${p.border}"
    theme[mem_box]="${p.border}"
    theme[net_box]="${p.border}"
    theme[proc_box]="${p.border}"
    theme[div_line]="${p.border}"
    theme[temp_start]="${p.ok}"
    theme[temp_mid]="${p.warn}"
    theme[temp_end]="${p.error}"
    theme[cpu_start]="${p.ok}"
    theme[cpu_mid]="${p.warn}"
    theme[cpu_end]="${p.accent}"
    theme[free_start]="${p.ok}"
    theme[free_mid]="${p.ok}"
    theme[free_end]="${p.ok}"
    theme[cached_start]="${p.info}"
    theme[cached_mid]="${p.info}"
    theme[cached_end]="${p.info}"
    theme[available_start]="${p.warn}"
    theme[available_mid]="${p.warn}"
    theme[available_end]="${p.warn}"
    theme[used_start]="${p.accent}"
    theme[used_mid]="${p.accent}"
    theme[used_end]="${p.accent}"
    theme[download_start]="${p.info}"
    theme[download_mid]="${p.info}"
    theme[download_end]="${p.info}"
    theme[upload_start]="${t.keyword}"
    theme[upload_mid]="${t.keyword}"
    theme[upload_end]="${t.keyword}"
  '';

  programs.yazi = {
    enable = true;
    settings.flavor = { dark = "renai"; light = "renai"; };
    flavors.renai = yaziFlavor;
  };

  programs.helix = {
    settings.theme = "renai";
    themes.renai = {
      "ui.background" = { bg = p.bg; fg = p.fg; };
      "ui.text" = p.fg;
      "ui.text.focus" = p.fgBright;
      "ui.text.inactive" = p.muted;
      "ui.text.info" = { fg = p.fg; bg = p.surfaceRaised; };
      "ui.selection" = { bg = p.selection; };
      "ui.selection.primary" = { bg = p.selection; };
      "ui.cursor" = { fg = p.bg; bg = p.accent; };
      "ui.cursor.primary" = { fg = p.bg; bg = p.accent; };
      "ui.cursor.match" = { fg = p.bg; bg = p.warn; };
      "ui.cursorline.primary" = { bg = p.surface; };
      "ui.cursorcolumn.primary" = { bg = p.surface; };
      "ui.linenr" = { fg = p.muted; };
      "ui.linenr.selected" = { fg = p.accent; modifiers = [ "bold" ]; };
      "ui.statusline" = { fg = p.fg; bg = p.surface; };
      "ui.statusline.inactive" = { fg = p.muted; bg = p.surface; };
      "ui.statusline.normal" = { fg = p.bg; bg = p.accent; modifiers = [ "bold" ]; };
      "ui.statusline.insert" = { fg = p.bg; bg = p.info; modifiers = [ "bold" ]; };
      "ui.statusline.select" = { fg = p.bg; bg = t.keyword; modifiers = [ "bold" ]; };
      "ui.popup" = { fg = p.fg; bg = p.overlay; };
      "ui.popup.info" = { fg = p.fg; bg = p.overlay; };
      "ui.window" = { fg = p.border; };
      "ui.help" = { fg = p.fg; bg = p.overlay; };
      "ui.menu" = { fg = p.fg; bg = p.overlay; };
      "ui.menu.selected" = { fg = p.fgBright; bg = p.selection; modifiers = [ "bold" ]; };
      "ui.menu.scroll" = { fg = p.accent; bg = p.surfaceRaised; };
      "ui.virtual.whitespace" = p.borderStrong;
      "ui.virtual.ruler" = { bg = p.surfaceRaised; };
      "ui.virtual.inlay-hint" = { fg = p.muted; bg = p.surface; };
      "ui.virtual.wrap" = p.muted;
      "ui.highlight" = { bg = p.selection; };
      "ui.highlight.frameline" = { bg = p.surfaceRaised; };
      "ui.debug" = p.warn;
      "diagnostic.error" = { underline = { color = p.error; style = "curl"; }; };
      "diagnostic.warning" = { underline = { color = p.warn; style = "curl"; }; };
      "diagnostic.info" = { underline = { color = p.info; style = "curl"; }; };
      "diagnostic.hint" = { underline = { color = p.ok; style = "curl"; }; };
      error = p.error;
      warning = p.warn;
      info = p.info;
      hint = p.ok;
      comment = { fg = t.comment; modifiers = [ "italic" ]; };
      keyword = t.keyword;
      "keyword.control" = t.keyword;
      "keyword.directive" = t.attribute;
      "keyword.function" = t.keyword;
      "keyword.operator" = t.operator;
      "keyword.storage" = t.keyword;
      operator = t.operator;
      type = t.type;
      "type.builtin" = t.type;
      "type.enum.variant" = t.constant;
      constructor = t.type;
      function = t.function;
      "function.builtin" = t.attribute;
      "function.macro" = t.attribute;
      "function.method" = t.function;
      variable = p.fg;
      "variable.builtin" = t.constant;
      "variable.other.member" = t.property;
      "variable.parameter" = { fg = t.property; modifiers = [ "italic" ]; };
      constant = t.constant;
      "constant.builtin" = t.constant;
      "constant.builtin.boolean" = t.constant;
      "constant.character" = t.string;
      "constant.character.escape" = t.attribute;
      "constant.numeric" = t.number;
      string = t.string;
      "string.regexp" = t.attribute;
      "string.special" = t.constant;
      "string.special.symbol" = t.constant;
      attribute = t.attribute;
      label = t.constant;
      namespace = t.type;
      special = t.constant;
      tag = t.attribute;
      punctuation = t.punctuation;
      "punctuation.bracket" = t.punctuation;
      "punctuation.delimiter" = t.punctuation;
      "punctuation.special" = t.attribute;
      "markup.heading" = { fg = p.accent; modifiers = [ "bold" ]; };
      "markup.list" = p.accent;
      "markup.bold" = { fg = p.fgBright; modifiers = [ "bold" ]; };
      "markup.italic" = { fg = p.fg; modifiers = [ "italic" ]; };
      "markup.strikethrough" = { modifiers = [ "crossed_out" ]; };
      "markup.link.url" = { fg = p.info; modifiers = [ "underlined" ]; };
      "markup.link.text" = t.function;
      "markup.quote" = t.comment;
      "markup.raw" = p.code;
      "diff.plus" = p.ok;
      "diff.minus" = p.error;
      "diff.delta" = p.warn;
    };
  };

  # eza reads EZA_COLORS with the same roles as LS_COLORS. Truecolor SGR keeps
  # file listings consistent even when the host terminal only exposes ANSI.
  home.sessionVariables.EZA_COLORS = lib.concatStringsSep ":" [
    "reset" "di=38;2;106;168;255" "ln=38;2;92;207;224" "pi=38;2;232;197;71"
    "so=38;2;199;146;234" "bd=38;2;232;197;71" "cd=38;2;232;197;71"
    "ex=38;2;95;211;141" "fi=38;2;212;212;212" "or=38;2;255;107;107"
    "ur=38;2;232;197;71" "uw=38;2;255;107;107" "ux=38;2;95;211;141"
    "ue=38;2;95;211;141" "gr=38;2;232;197;71" "gw=38;2;255;107;107"
    "gx=38;2;95;211;141" "tr=38;2;232;197;71" "tw=38;2;255;107;107"
    "tx=38;2;95;211;141" "su=38;2;255;77;109" "sf=38;2;255;77;109"
    "xa=38;2;92;207;224" "uu=38;2;180;194;224" "gu=38;2;180;194;224"
    "sn=38;2;143;143;143" "sb=38;2;143;143;143" "df=38;2;143;143;143"
    "ds=38;2;143;143;143" "ga=38;2;95;211;141" "gm=38;2;232;197;71"
    "gd=38;2;255;107;107" "gv=38;2;199;146;234" "gt=38;2;106;168;255"
    "xx=38;2;143;143;143" "da=38;2;143;143;143" "in=38;2;106;168;255"
    "bl=38;2;92;207;224" "hd=38;2;143;143;143" "lp=38;2;92;207;224"
    "cc=38;2;255;107;107"
  ];

  xdg.configFile."fend/config.toml".text = ''
    enable-colors = "auto"

    [colors]
    number = { foreground = "yellow" }
    string = { foreground = "green" }
    identifier = { foreground = "white" }
    keyword = { foreground = "magenta", bold = true }
    built-in-function = { foreground = "blue", bold = true }
    date = { foreground = "cyan" }
    other = { foreground = "white" }
  '';

  xdg.dataFile."radare2/cons/renai".text = ''
    # Native radare2 theme; rgb: values are independent of terminal ANSI.
    ecd
    ec ai.exec rgb:5fd38d
    ec ai.read rgb:6aa8ff
    ec ai.write rgb:ff6b6b
    ec str rgb:a5d6a7
    ec args rgb:e8c547
    ec b0x00 rgb:141414
    ec b0x7f rgb:333333
    ec b0xff rgb:d4d4d4
    ec btext rgb:8f8f8f
    ec comment rgb:8c8c8c
    ec creg rgb:ff4d6d
    ec flag rgb:5ccfe0
    ec fline rgb:82aaff
    ec flow rgb:9a9a9a
    ec flow2 rgb:d4d4d4
    ec fname rgb:82aaff
    ec graph.traced rgb:5fd38d
    ec graph.box rgb:333333
    ec graph.box2 rgb:ff4d6d
    ec graph.box3 rgb:6aa8ff
    ec graph.box4 rgb:6aa8ff
    ec diff.match rgb:6aa8ff
    ec graph.current rgb:f5f5f5
    ec graph.false rgb:ff6b6b
    ec graph.true rgb:5fd38d
    ec graph.trufae rgb:5fd38d
    ec help rgb:a5d6a7
    ec input rgb:d4d4d4
    ec jmp rgb:c792ea
    ec label rgb:7fd4c1
    ec linehl rgb:2e2e2e
    ec mov rgb:d4d4d4
    ec nop rgb:8f8f8f
    ec num rgb:e8c547
    ec addr rgb:f7a8bc
    ec other rgb:8f8f8f
    ec prompt rgb:ff4d6d
    ec call rgb:82aaff
    ec reg rgb:7fd4c1
    ec ret rgb:c792ea
    ec swi rgb:c792ea
    ec trap rgb:ff6b6b
    ec cmp rgb:5ccfe0
    ec math rgb:9a9a9a
    ec bin rgb:9a9a9a
    ec push rgb:82aaff
    ec pop rgb:82aaff
    ec cjmp rgb:c792ea
    ec ucall rgb:6aa8ff
    ec ujmp rgb:c792ea
    ec usrcmt rgb:ff4d6d
    ec var rgb:b4c2e0
    ec var.type rgb:7fd4c1
    ec var.addr rgb:f7a8bc
    ec var.name rgb:b4c2e0
    ec widget.bg rgb:d4d4d4 rgb:0c0c0c
    ec widget.sel rgb:ff4d6d rgb:2e2e2e
  '';
  xdg.configFile."radare2/radare2rc".text = ''
    eco renai
    scr.color=3
  '';
}
