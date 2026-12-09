# VRCX-0, a Rust rewrite of the VRCX VRChat companion by a former VRCX maintainer
# (https://github.com/Map1en/VRCX-0). Imports existing VRCX data.
#
# Not in nixpkgs (nixpkgs' `vrcx` is the original), so this wraps the official
# release AppImage, like packages/limusic.nix. Tracks stable releases, not the
# betas. The hash is the SHA-256 GitHub publishes for the asset. To bump:
#   gh api repos/Map1en/VRCX-0/releases/latest \
#     --jq '.tag_name, (.assets[]|select(.name|test("linux_x86_64.AppImage$"))|.digest)'
# Its in-app updater cannot replace a file in the Nix store; update here.
{
  lib,
  appimageTools,
  fetchurl,
}: let
  pname = "vrcx-0";
  version = "2.36.0";
  src = fetchurl {
    url = "https://github.com/Map1en/VRCX-0/releases/download/v${version}/VRCX-0_${version}_linux_x86_64.AppImage";
    sha256 = "8b905e38e2799dd9cdfe459ceaaa8d9782df10c8f4df2bb2c0864aa2a5a080d5";
  };
  contents = appimageTools.extract { inherit pname version src; };
in
  appimageTools.wrapType2 {
    inherit pname version src;

    extraInstallCommands = ''
      desktop=$(find ${contents} -maxdepth 1 -name '*.desktop' | head -n1)
      if [ -n "$desktop" ]; then
        install -Dm444 "$desktop" $out/share/applications/${pname}.desktop
        sed -i 's|^Exec=[^ ]*|Exec=${pname}|' $out/share/applications/${pname}.desktop
      fi
      cp -r ${contents}/usr/share/icons $out/share/ 2>/dev/null || true
    '';

    meta = {
      description = "VRChat companion app (friends, worlds, notifications), rewrite of VRCX";
      homepage = "https://github.com/Map1en/VRCX-0";
      license = lib.licenses.gpl3Only;
      sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
      platforms = [ "x86_64-linux" ];
      mainProgram = pname;
    };
  }
