# Universal home profile: everything that is identical on the server, laptop and
# desktop. Imported by modules/base.nix for the primary account.
#
# Graphical-only pieces (ghostty, fonts) live in home/graphical.nix, which only
# machines that import modules/graphical.nix pull in.
{
  lib,
  pkgs,
  lig,
  ren,
  renai,
  options,
  osConfig ? { },
  ...
}:
{
  imports = [
    ./rust.nix
    ./theme.nix
    ./hub.nix
    lig.homeModules.default
    ren.homeModules.default
  ];

  # ren (github.com/desu-renai/ren): `ren switch` and the rest on every host.
  # No `settings`: while they are empty, `ren init` writes config.toml itself.
  programs.ren.enable = true;

  # First Home Manager generation for this configuration; bump only for a
  # deliberate migration, never implicitly.
  home.stateVersion = "26.05";

  # fish is the interactive shell on every host: the desktop already logs into
  # fish, so the server follows instead of keeping a second shell vocabulary.
  programs.fish = {
    enable = true;
    # Same interactive behaviour as the old ~/.config/fish/config.fish: no
    # greeting text, pfetch instead of the old catnap fetch.
    interactiveShellInit = ''
      set -g fish_greeting
      pfetch
    '';
    shellAliases = {
      cat = "bat";
      du = "dust";
      ls = "eza --icons -a -G -l --color=always --group-directories-first";
    };
  };

  programs.starship = {
    enable = true;
    enableFishIntegration = true;
  };
  # The prompt config is copied verbatim from ~/.config/starship.toml, so it can
  # still be edited/diffed as plain TOML instead of a Nix attrset.
  xdg.configFile."starship.toml".text = import ../palette-fill.nix (builtins.readFile ./files/starship.toml);

  programs.zoxide = {
    enable = true;
    enableFishIntegration = true;
  };

  programs.fzf = {
    enable = true;
    enableFishIntegration = true;
  }
  # Ctrl-R belongs to atuin (below); fzf keeps Ctrl-T and Alt-C. Only newer
  # Home Manager (the unstable hosts) has the option; the stable one's fzf
  # yields Ctrl-R to atuin anyway, since atuin is sourced later.
  // lib.optionalAttrs (options.programs.fzf ? historyWidget) {
    historyWidget.command = "";
  };

  # Lig: IDE-style terminal autocomplete popup (works in Ghostty, SSH, etc.).
  # Colors live in home/theme.nix.
  programs.lig = {
    enable = true;
    enableFishIntegration = true;
    # lig 1.4.10's git_add_* tests run `git` in the build sandbox, but its flake
    # gives the check phase no git, so they fail with ENOENT. Supply it; drop
    # this once upstream adds git to nativeCheckInputs.
    package = lig.packages.${pkgs.stdenv.hostPlatform.system}.default.overrideAttrs (old: {
      nativeCheckInputs = (old.nativeCheckInputs or [ ]) ++ [ pkgs.git ];
    });
  };

  programs.git = {
    enable = true;
    settings = {
      user = {
        name = "desu";
        email = "git@desu.re";
      };
      init.defaultBranch = "main";
      diff.algorithm = "histogram";
      merge.conflictStyle = "zdiff3";
      rerere.enabled = true;
      fetch.prune = true;
      push.autoSetupRemote = true;
      branch.sort = "-committerdate";
    };
  };
  # programs.gh also registers the `gh auth git-credential` helper for
  # github.com and gist.github.com; on a new machine run `gh auth login` once
  # (the token is a secret and never lives in this repo; gh keeps it in the
  # keyring / hosts.yml, which stay writable).
  #
  # config.yml is a read-only store symlink, so anything `gh auth login` would
  # write there ("open .../config.yml: read-only file system") has to be
  # declared here instead.
  programs.gh = {
    enable = true;
    settings = {
      git_protocol = "https";
      # gh waits for its browser command to exit before it starts polling for
      # the token. xdg-open runs Firefox in the foreground when no Firefox is
      # open yet, so `gh auth login` hung until the whole browser was closed
      # (and Firefox's stderr, e.g. "[GFX1-]: Decoder missing TFI", landed in
      # the terminal). Detach it so gh returns immediately. macOS keeps gh's
      # default, `open`, which already returns at once.
      browser = lib.mkIf pkgs.stdenv.hostPlatform.isLinux "${pkgs.writeShellScript "gh-browser" ''
        ${pkgs.util-linux}/bin/setsid -f ${pkgs.xdg-utils}/bin/xdg-open "$@" >/dev/null 2>&1
      ''}";
    };
  };

  # delta pages git diff/log/blame through a syntax-highlighting viewer;
  # enableGitIntegration wires core.pager, interactive.diffFilter and pager.blame
  # into the git config generated above.
  programs.delta = {
    enable = true;
    enableGitIntegration = true;
    options = {
      navigate = true;
      line-numbers = true;
      side-by-side = true;
    };
  };

  # lazygit: TUI git client, available as `lg`. Nerd Fonts v3 icons only render
  # where a Nerd Font is active (graphical profile installs one).
  programs.lazygit = {
    enable = true;
    settings.gui.nerdFontsVersion = "3";
  };

  # direnv + nix-direnv: `use flake` in a .envrc loads the project devShell.
  programs.direnv = {
    enable = true;
    nix-direnv.enable = true;
    enableFishIntegration = true;
  };

  programs.btop.enable = true;

  # Helix is the only terminal editor on every host; home/theme.nix supplies
  # the Renai palette. No vim/vis/nvim here by design - the graphical editor is
  # zed (home/graphical.nix).
  programs.helix.enable = true;

  # Same SSH aliases on every host. Only aliases and directives live here - key
  # material stays on each machine, and host-specific addresses can be added per
  # host later without touching this block.
  programs.ssh = {
    enable = true;
    # Declare the globals explicitly instead of relying on the deprecated
    # enableDefaultConfig defaults (ControlMaster multiplexing on by default).
    enableDefaultConfig = false;
    settings = {
      github = {
        HostName = "github.com";
        User = "git";
      };
      gist = {
        HostName = "gist.github.com";
        User = "git";
      };
      "*" = {
        AddKeysToAgent = "yes";
        ForwardAgent = false;
        HashKnownHosts = false;
        UserKnownHostsFile = "~/.ssh/known_hosts";
        ServerAliveInterval = 60;
        ServerAliveCountMax = 3;
        ControlMaster = "auto";
        ControlPath = "~/.ssh/master-%r@%n:%p";
        ControlPersist = "10m";
      };
    };
  };

  # Cargo: sccache as the compiler wrapper plus mold as the linker, so Rust
  # builds reuse the cache and link fast on every host. `pkgs.mold` ships
  # bin/ld.mold, which is exactly what `-fuse-ld=mold` resolves in PATH.
  #
  # The wrapper is an absolute path: a bare "sccache" is whichever one PATH
  # finds first, and a project dev shell that ships its own nixpkgs sccache
  # would then compile without the fleet's patches (modules/hub-fleet.nix).
  home.file.".cargo/config.toml".text = ''
    [build]
    rustc-wrapper = "${lib.getExe' (osConfig.desu.hubFleet.sccache or pkgs.sccache) "sccache"}"
    ${lib.optionalString (
      (osConfig.desu.hubFleet.cargoJobs or null) != null
    ) "jobs = ${toString osConfig.desu.hubFleet.cargoJobs}"}

    [target.x86_64-unknown-linux-gnu]
    rustflags = ["-C", "link-arg=-fuse-ld=mold"]
  '';

  home.sessionVariables = {
    EDITOR = "hx";
    VISUAL = "hx";
  };

  # One shell history for every machine: atuin, synced (end-to-end encrypted)
  # through the server on desu over the tailnet (modules/hub-fleet.nix).
  # Ctrl-R searches all of it; the up arrow stays fish's own. `hub join` logs
  # a machine in once; until then atuin keeps history locally.
  programs.atuin = {
    enable = true;
    enableFishIntegration = true;
    flags = [ "--disable-up-arrow" ];
    settings = {
      sync_address =
        let
          fleet = import ../modules/hub-nodes.nix;
        in
        "http://${fleet.hub}.${fleet.tailnet}:${toString fleet.ports.atuin}";
      auto_sync = true;
      sync_frequency = "5m";
      update_check = false;
      style = "compact";
      inline_height = 20;
      # Ctrl-R searches every machine's history (Ctrl-R again cycles the
      # filter: this host, this session, this directory).
      filter_mode = "global";
      filter_mode_shell_up_key_binding = "session";
      search_mode = "fuzzy";
      enter_accept = false;
      secrets_filter = true;
    };
  };

  home.packages = with pkgs; [
    # renai (github.com/desu-renai/renai, private): the flake input alone
    # installs nothing.
    renai.packages.${pkgs.stdenv.hostPlatform.system}.default
    pfetch-rs # replaces catnap
    eza
    dust
    ripgrep
    fd
    jq
    # Other language toolchains; Rust lives in home/rust.nix.
    ruff
    bun
    uv
    go
    # General CLI tools.
    act # run GitHub Actions locally
    unzip
    _7zz # official 7-Zip; the binary is `7zz`
    pandoc
    android-tools # adb
    scrcpy
    magic-wormhole # wormhole send/receive
    dog # DNS client
    imagemagick
    ipinfo # ipinfo-cli
    iperf3
    fend # TUI calculator
    yt-dlp
    typst
    zstd
    kondo # project build-artifact cleaner
    ffmpeg
    radare2 # r2
  ];
}
