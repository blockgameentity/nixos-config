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
  imports = [ ./wayvr.nix ];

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

  # VRAM has no MemoryHigh: nothing can throttle a process's GPU allocations.
  # When the Unity Editor fills the 24 GiB (Kisetter's blend shape generator on
  # 2026-12-18), the compositor's own allocations fail. Wayfire survives that
  # now (patches/wayfire-survive-vram-exhaustion.patch), but Unity and other
  # clients can still crash. This warns early enough to save, and logs who uses
  # VRAM (`journalctl --user -u vram-watch`). Per the session policy it kills
  # nothing.
  systemd.user.services.vram-watch = {
    Unit.Description = "Warn before VRAM runs out; log per-process VRAM use";
    Install.WantedBy = [ "default.target" ];
    Service = {
      Restart = "always";
      RestartSec = 10;
      ExecStart = lib.getExe (
        pkgs.writeShellApplication {
          name = "vram-watch";
          runtimeInputs = [
            pkgs.coreutils
            pkgs.gawk
            pkgs.libnotify
          ];
          text = ''
            # The driver's nvidia-smi, so it always matches the loaded kernel module.
            smi=/run/current-system/sw/bin/nvidia-smi
            warn_mib=3072     # first notification
            critical_mib=1024 # second, critical notification
            level=0 last_log=0

            top_users() {
              # "Unity 21034 MiB, ame 295 MiB, ..." from the per-process table.
              "$smi" -q -d PIDS | awk -F' : ' '
                /Process ID/ {pid=$2}
                /Name/ {name=$2; sub(/ .*/, "", name); sub(/.*\//, "", name)}
                /Used GPU Memory/ {split($2, m, " "); print m[1], name " (" pid ")"}
              ' | sort -rn | head -n "''${1:-3}" | awk '{mib=$1; $1=""; printf "%s%s %s MiB", sep, substr($0, 2), mib; sep=", "}'
            }

            # One nvidia-smi for good: every start and stop of a GPU program takes the
            # driver's global lock, which other programs' frames wait for. If it ends,
            # so does this, and systemd starts it again.
            while IFS=', ' read -r used total; do
              free=$((total - used))
              now=$(date +%s)

              if (( now - last_log >= 300 )) || { (( free < 6144 )) && (( now - last_log >= 10 )); }; then
                echo "VRAM: $used of $total MiB used, $free MiB free. Top: $(top_users 5)"
                last_log=$now
              fi

              if (( free < critical_mib && level < 2 )); then
                notify-send -u critical -a VRAM "VRAM almost exhausted" "Only $free MiB free. Save in Unity now; apps may start crashing. Top: $(top_users 2)"
                level=2
              elif (( free < warn_mib && level < 1 )); then
                notify-send -u critical -a VRAM "VRAM running low" "$free MiB free. Top: $(top_users 2)"
                level=1
              elif (( free > warn_mib + 2048 )); then
                level=0
              fi
            done < <("$smi" --query-gpu=memory.used,memory.total --format=csv,noheader,nounits -l 2)
          '';
        }
      );
    };
  };

  home.packages = with pkgs; [
    alcomInUnityEnv
    desu.mirrordweller # VRChat companion, desktop only
    unityhub # with CJK fonts (above)
    cudaPackages.cudatoolkit # nvcc + CUDA libraries for local work
    # Comics, novels and anime (github.com/medium-gh/scancore), from source:
    # packages/scancore.nix. Here only, not on the laptop.
    (callPackage ../packages/scancore.nix { })
  ];
}
