# Home profile for the desktop only (imported by modules/desktop.nix).
# Anything both machines need belongs in home/shared.nix or home/graphical.nix.
{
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

  alcom = pkgs.callPackage ../packages/alcom.nix { }; # gui-v1.2.0-beta.6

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

  # One-time (and repeatable) install of that editor through Unity Hub, with
  # Windows build support so PC avatars/worlds can be built and uploaded.
  # Quest/Android: `vrchat-unity-install --module android --childModules`.
  vrchatUnityInstall = pkgs.writeShellApplication {
    name = "vrchat-unity-install";
    runtimeInputs = [ unityhub ];
    text = ''
      unityhub -- --headless install \
        --version ${vrchatUnity.version} \
        --changeset ${vrchatUnity.changeset} \
        --module windows-mono \
        "$@"
      unityhub -- --headless editors --installed
    '';
  };
in
{
  home.packages = with pkgs; [
    alcomInUnityEnv
    (callPackage ../packages/vrcx-0.nix { }) # VRChat companion; wraps the release AppImage
    unityhub # with CJK fonts (above)
    vrchatUnityInstall
    cudaPackages.cudatoolkit # nvcc + CUDA libraries for local work
  ];
}
