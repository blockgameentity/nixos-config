# Home profile for the desktop only (imported by modules/desktop.nix).
# Anything both machines need belongs in home/shared.nix or home/graphical.nix.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  # The Unity version the VRChat SDK requires. The changeset comes from
  #   https://services.api.unity.com/unity/editor/release/v1/releases?version=<version>
  # (`shortRevision`); Unity Hub's command-line install needs both.
  vrchatUnity = {
    version = "6000.0.67f1";
    changeset = "78a1c2bbeb6a";
  };

  # Unity Hub, and the FHS environment it runs editors in, with CJK fonts: the
  # editor finds fonts by scanning /usr/share/fonts inside that environment,
  # not through the system's fontconfig, so Noto CJK must be in the env itself.
  unityhub = pkgs.unityhub.override {
    extraPkgs = p: [
      p.noto-fonts-cjk-sans
      p.noto-fonts-cjk-serif
    ];
  };

  alcom = pkgs.callPackage ../packages/alcom.nix { }; # also packages.x86_64-linux.alcom (update bot)

  # The Unity Editor is a prebuilt binary that expects an ordinary Linux
  # filesystem. Unity Hub runs it inside its FHS environment, but ALCOM starts
  # the editor itself, so outside that environment "Open Unity" fails. Run
  # ALCOM inside the same environment: everything it launches inherits it.
  alcomInUnityEnv = pkgs.symlinkJoin {
    name = "alcom-unity-env-${alcom.version}";
    paths = [ alcom ];
    postBuild = ''
      rm $out/bin/ALCOM
      cat > $out/bin/ALCOM <<EOF
      #!${pkgs.runtimeShell}
      exec ${unityhub.fhsEnv}/bin/unityhub-fhs-env ${alcom}/bin/ALCOM "\$@"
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

  # Where Unity Hub installs editors, and the parts VRChat needs from this one:
  # the editor and Windows build support (PC uploads).
  editorDir = "${config.home.homeDirectory}/Unity/Hub/Editor/${vrchatUnity.version}";
  windowsSupport = "${editorDir}/Editor/Data/PlaybackEngines/WindowsStandaloneSupport";

  # Installs whichever of the two is missing, through Unity Hub so Hub keeps
  # managing the editor (modules, updates, removal). Run by the user service
  # below only when something is missing.
  ensureVrchatUnity = pkgs.writeShellApplication {
    name = "ensure-vrchat-unity";
    runtimeInputs = [ unityhub ];
    text = ''
      if [ ! -x "${editorDir}/Editor/Unity" ]; then
        unityhub -- --headless install \
          --version ${vrchatUnity.version} \
          --changeset ${vrchatUnity.changeset} \
          --module windows-mono
      elif [ ! -d "${windowsSupport}" ]; then
        unityhub -- --headless install-modules \
          --version ${vrchatUnity.version} \
          --module windows-mono
      fi
    '';
  };
in
{
  # Declares that VRChat's Unity is installed. The conditions skip the unit
  # entirely when the editor and Windows support already exist, so on a set-up
  # machine it does nothing; on a fresh one it installs them after login (a
  # multi-GB download, retried every 15 minutes until it succeeds).
  # Status: systemctl --user status vrchat-unity; log: journalctl --user -u vrchat-unity
  systemd.user.services.vrchat-unity = {
    Unit = {
      Description = "Install Unity ${vrchatUnity.version} with Windows build support for VRChat";
      ConditionPathExists = [
        "|!${editorDir}/Editor/Unity"
        "|!${windowsSupport}"
      ];
      StartLimitIntervalSec = 0;
    };
    Service = {
      Type = "oneshot";
      ExecStart = lib.getExe ensureVrchatUnity;
      Restart = "on-failure";
      RestartSec = "15min";
      Nice = 10;
    };
    Install.WantedBy = [ "default.target" ];
  };

  home.packages = with pkgs; [
    alcomInUnityEnv
    (callPackage ../packages/vrcx-0.nix { }) # VRChat companion; wraps the release AppImage
    unityhub # with CJK fonts (above)
    cudaPackages.cudatoolkit # nvcc + CUDA libraries for local work
  ];
}
