# SCANCORE (github.com/medium-gh/scancore): comics, novels and anime in one
# Qt app. Built from a release tag the way its Arch package does it
# (packaging/aur/PKGBUILD); the desktop only (home/desktop.nix). To update:
# bump `version`, then put the hash from
#   nix flake prefetch github:medium-gh/scancore/vVERSION
# in `src`, and lexbor's likewise if cmake/Dependencies.cmake moves its tag.
#
# Left out: the Kotlin extension host (a Gradle build that downloads its
# libraries; on the desktop SCANCORE downloads the Extensions runtime itself
# at first use, a generic Linux Java that runs through nix-ld,
# modules/graphical.nix), the optional Python novel pack (downloaded into the
# app, like Arch's package leaves it out), and the tests.
{
  lib,
  stdenv,
  fetchFromGitHub,
  cmake,
  ninja,
  pkg-config,
  qt6,
  mpv-unwrapped,
  libavif,
  zlib,
}:
let
  # cmake/Dependencies.cmake fetches it at configure time; the sandbox has no
  # network, so it comes from here.
  lexbor = fetchFromGitHub {
    owner = "lexbor";
    repo = "lexbor";
    tag = "v2.7.0";
    hash = "sha256-MFwsXMiqKnkHRQkNrl34UDFfRQq1Q5gOYfsE56ZgWwY=";
  };
in
stdenv.mkDerivation (finalAttrs: {
  pname = "scancore";
  version = "2.18.1";

  src = fetchFromGitHub {
    owner = "medium-gh";
    repo = "scancore";
    tag = "v${finalAttrs.version}";
    hash = "sha256-gfVWIZu8j8rGTxUAVaZIniQYXJUhqnNii2EhSrwZFNw=";
  };

  # Qt 6.12 added a QList::append overload that makes a bare {...} ambiguous.
  postPatch = ''
    substituteInPlace src/app/Sync.cpp \
      --replace-fail 'entries.append({' 'entries.append(Sync::Entry{'
  '';

  nativeBuildInputs = [
    cmake
    ninja
    pkg-config
    qt6.wrapQtAppsHook
    qt6.qttools # LinguistTools: the translations
  ];

  buildInputs = [
    qt6.qtbase
    qt6.qtdeclarative
    qt6.qtsvg
    qt6.qtimageformats
    qt6.qtspeech
    qt6.qtwebengine # embedded web players, site verification windows
    qt6.qtwayland
    mpv-unwrapped # libmpv: native video playback
    libavif
    zlib
  ];

  cmakeFlags = [
    (lib.cmakeFeature "FETCHCONTENT_SOURCE_DIR_LEXBOR" "${lexbor}")
    (lib.cmakeBool "FETCHCONTENT_FULLY_DISCONNECTED" true)
    (lib.cmakeBool "SCANCORE_BUILD_TESTS" false)
    (lib.cmakeBool "SCANCORE_WITH_EXTENSION_HOST" false)
    (lib.cmakeBool "SCANCORE_WITH_NOVEL_PACK_INSTALLER" false)
  ];

  # The app's own install rule is the binary alone: the launcher entry, icon,
  # file types and AppStream data come from packaging/linux.
  postInstall = ''
    install -Dm644 $src/packaging/linux/com.mediumdev.scancore.desktop \
      $out/share/applications/com.mediumdev.scancore.desktop
    install -Dm644 $src/resources/branding/scancore.svg \
      $out/share/icons/hicolor/scalable/apps/com.mediumdev.scancore.svg
    install -Dm644 $src/packaging/linux/com.mediumdev.scancore.png \
      $out/share/icons/hicolor/256x256/apps/com.mediumdev.scancore.png
    install -Dm644 $src/packaging/linux/com.mediumdev.scancore.xml \
      $out/share/mime/packages/com.mediumdev.scancore.xml
    install -Dm644 $src/packaging/linux/com.mediumdev.scancore.metainfo.xml \
      $out/share/metainfo/com.mediumdev.scancore.metainfo.xml
  '';

  meta = {
    description = "Comics, novels and anime in one app";
    homepage = "https://github.com/medium-gh/scancore";
    license = lib.licenses.mit;
    mainProgram = "scancore";
    platforms = [ "x86_64-linux" ];
  };
})
