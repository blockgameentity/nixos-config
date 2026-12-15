# Home profile for the desktop only (imported by modules/desktop.nix).
# Anything both machines need belongs in home/shared.nix or home/graphical.nix.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  # The Unity Editor VRChat requires, with Windows build support, built by Nix
  # (packages/unity-editor.nix). Bump the version there when VRChat moves.
  unityEditor = pkgs.callPackage ../packages/unity-editor.nix { };

  # Unity Hub, and the FHS environment it runs editors in, with CJK fonts: the
  # editor finds fonts by scanning /usr/share/fonts inside that environment,
  # not through the system's fontconfig, so Noto CJK must be in the env itself.
  unityhub = pkgs.unityhub.override {
    extraPkgs = p: [
      p.noto-fonts-cjk-sans
      p.noto-fonts-cjk-serif
    ];
  };

  alcom = pkgs.desu.alcom; # github.com/blockgameentity/pkgs

  # The Unity Editor is a prebuilt binary that expects an ordinary Linux
  # filesystem. Unity Hub runs it inside its FHS environment, but ALCOM starts
  # the editor itself, so outside that environment "Open Unity" fails. Run
  # ALCOM inside the same environment: everything it launches inherits it.
  #
  # It also runs in its own scope in app-unity.slice (below), so the editor it
  # starts inherits Unity's memory limit. Without a user manager (no session
  # bus) it starts directly instead of failing.
  alcomInUnityEnv = pkgs.symlinkJoin {
    name = "alcom-unity-env-${alcom.version}";
    paths = [ alcom ];
    postBuild = ''
      rm $out/bin/ALCOM
      cat > $out/bin/ALCOM <<EOF
      #!${pkgs.runtimeShell}
      # Launchers start apps with the user manager's soft open-file limit
      # (1024), and copying a project opens more files than that at once
      # ("Too many open files", os error 24). Raise it to the hard limit; the
      # editor ALCOM starts inherits it.
      ulimit -Sn "\$(ulimit -Hn)" 2>/dev/null || true
      run=(${unityhub.fhsEnv}/bin/unityhub-fhs-env ${alcom}/bin/ALCOM "\$@")
      if ${pkgs.systemd}/bin/systemctl --user show-environment >/dev/null 2>&1; then
        # An explicit name: launchers such as walker start this script with
        # systemd-run --scope too, and the default name (run-p<PID>-i<pidfd>)
        # would be the launcher's scope, as exec keeps the PID.
        exec ${pkgs.systemd}/bin/systemd-run --user --scope --quiet --collect \
          --unit=app-alcom-\$\$ --slice=app-unity.slice -- "\''${run[@]}"
      fi
      exec "\''${run[@]}"
      EOF
      chmod +x $out/bin/ALCOM
      # Point the menu entry at this wrapper, not the unwrapped binary.
      for entry in $out/share/applications/*.desktop; do
        [ -e "$entry" ] || continue
        target=$(readlink -f "$entry")
        rm "$entry"
        sed "s|^Exec=[^ ]*|Exec=$out/bin/ALCOM|" "$target" > "$entry"
      done
    '';
    inherit (alcom) meta;
  };

in
{
  # Install the editor where Unity Hub installs editors, so Hub and ALCOM both
  # find it without configuration. It must be a writable copy, not a link into
  # the store: Unity's package manager copies built-in packages out of the
  # editor into each project and then renames them, which fails with EACCES
  # when they come from read-only store files. On btrfs (/nix and /home here)
  # `--reflink` makes the copy instant and free of extra disk space.
  #
  # Only folders carrying our stamp file are replaced or removed; an editor
  # installed some other way (Unity Hub) is left alone with a warning.
  home.activation.unityEditor = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    editors="${config.home.homeDirectory}/Unity/Hub/Editor"
    dest="$editors/${unityEditor.version}"
    stamp=".nix-unity-editor"
    want="${unityEditor}"
    if [ -e "$dest" ] && [ ! -e "$dest/$stamp" ]; then
      warnEcho "Unity: $dest exists and was not installed by Nix; leaving it alone. Uninstall it in Unity Hub to let Nix manage it."
    elif [ "$(cat "$dest/$stamp" 2>/dev/null)" != "$want" ]; then
      run mkdir -p "$editors"
      run rm -rf "$dest.nix-new"
      run mkdir "$dest.nix-new"
      run cp -R --no-dereference --preserve=mode,timestamps,links --reflink=auto \
        "$want/Editor" "$dest.nix-new/Editor"
      run chmod -R u+w "$dest.nix-new"
      if [ -z "''${DRY_RUN:-}" ]; then echo "$want" > "$dest.nix-new/$stamp"; fi
      run rm -rf "$dest"
      run mv "$dest.nix-new" "$dest"
    fi
    # Remove editors Nix installed for an earlier pinned version.
    for old in "$editors"/*/; do
      old="''${old%/}"
      if [ "$old" != "$dest" ] && [ -e "$old/$stamp" ]; then
        run rm -rf "$old"
      fi
    done
  '';

  # Unity's memory limit. Asset imports can leak memory far beyond the
  # assets' size (an 880 MB import grew to 27 GiB resident + 20 GiB swap).
  # Above MemoryHigh, Unity alone reclaims and swaps its own memory and is
  # slowed down, instead of draining free memory until Wayfire dies. It is
  # a child of app.slice, so the app.slice limit (modules/memory.nix) still
  # covers it. No MemoryMax: per the session policy, work is slowed, not
  # killed.
  systemd.user.slices.app-unity = {
    Unit.Description = "Unity Editor and ALCOM";
    Slice.MemoryHigh = "18G";
  };

  home.packages = with pkgs; [
    alcomInUnityEnv
    desu.vrcx-0 # VRChat companion; wraps the release AppImage (blockgameentity/pkgs)
    unityhub # with CJK fonts (above)
    cudaPackages.cudatoolkit # nvcc + CUDA libraries for local work
    # Comics, novels and anime (github.com/medium-gh/scancore), from source:
    # packages/scancore.nix. Here only, not on the laptop.
    (callPackage ../packages/scancore.nix { })
  ];
}
