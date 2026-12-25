# Upstream ships the executable and licenses, but no Linux launcher.
{ lib, makeDesktopItem, mirrordweller, stdenv, symlinkJoin }:
let
  app = mirrordweller.packages.${stdenv.hostPlatform.system}.default;
  launcher = makeDesktopItem {
    # Mirrordweller keeps this app ID and checks for the scheme in the desktop ID.
    name = "com.vrcx-0.app";
    desktopName = "Mirrordweller";
    comment = "VRChat companion";
    exec = "${lib.getExe app} %u";
    icon = "mirrordweller";
    categories = [ "Network" ];
    keywords = [ "VRChat" ];
    mimeTypes = [ "x-scheme-handler/vrcx-0" ];
  };
in
symlinkJoin {
  inherit (app) name meta;
  paths = [ app launcher ];
  postBuild = ''
    install -Dm644 ${mirrordweller}/crates/gui-rune/assets/icons/icon.png \
      "$out/share/pixmaps/mirrordweller.png"
  '';
}
