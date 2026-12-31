# Plugins built against the same Wayfire derivation as the compositor. Both are
# master branches; move them together.
# winshadows lives in a separate repository; supply the pinned subproject source
# so the build never clones an unpinned HEAD through Meson's wrap file.
{
  lib,
  stdenv,
  fetchFromGitHub,
  meson,
  ninja,
  pkg-config,
  wayland-scanner,
  glib,
  git,
  wayfire,
  wayland,
  wayland-protocols,
  libevdev,
  boost,
  glm,
  libGL,
  vulkan-headers,
  libxkbcommon,
  pixman,
  libdrm,
  libinput,
  xcbutilwm,
  cairo,
  pango,
  librsvg,
  libxml2,
}:
stdenv.mkDerivation rec {
  pname = "wayfire-plugins-extra";
  version = "0.12.0-unstable-2026-12-19";

  src = fetchFromGitHub {
    owner = "WayfireWM";
    repo = "wayfire-plugins-extra";
    rev = "a2dbbf06494fca33c91785bcddc720dcb30af44b";
    hash = "sha256-cO/iHmzcT/DuonWPZzP5VKp2n9sg1JS41Reet8UYqXU=";
  };

  shadowsSrc = fetchFromGitHub {
    owner = "timgott";
    repo = "wayfire-shadows";
    rev = "4bfdbbf1abe40519183b9a1e1648a732bc656f13";
    hash = "sha256-V6oklt0kjJ2Wo+X36rnbxo3aMfshH3aA4Wbaeo46cLI=";
  };

  postPatch = ''
    mkdir -p subprojects/wayfire-shadows
    cp -r ${shadowsSrc}/. subprojects/wayfire-shadows/
    chmod -R u+w subprojects/wayfire-shadows
    patch -d subprojects/wayfire-shadows -p1 < ${../patches/wayfire-shadows-overlap.patch}

    # Upstream installs metadata into Wayfire's own output, which is read-only
    # under Nix. Keep it with the plugin package instead.
    substituteInPlace metadata/meson.build \
      --replace-fail "wayfire.get_variable(pkgconfig: 'metadatadir')" "join_paths(get_option('datadir'), 'wayfire', 'metadata')"
    substituteInPlace subprojects/wayfire-shadows/meson.build \
      --replace-fail "wayfire.get_variable( pkgconfig: 'metadatadir' )" "join_paths(get_option('datadir'), 'wayfire', 'metadata')"

    # Our own plugin: Unity cannot take the focus from another application.
    # See docs/wayfire.md.
    cp ${./wayfire-focus-guard/focus-guard.cpp} src/focus-guard.cpp
    cp ${./wayfire-focus-guard/focus-guard.xml} metadata/focus-guard.xml
    cat >> src/meson.build <<'EOF'

    shared_module('focus-guard', 'focus-guard.cpp',
      dependencies: [wayfire],
      install: true, install_dir: join_paths(get_option('libdir'), 'wayfire'))
    EOF
    cat >> metadata/meson.build <<'EOF'

    install_data('focus-guard.xml', install_dir: join_paths(get_option('datadir'), 'wayfire', 'metadata'))
    EOF
  '';

  nativeBuildInputs = [
    meson
    ninja
    pkg-config
    wayland-scanner
    glib
    git
  ];
  buildInputs = [
    wayfire
    wayland
    wayland-protocols
    libevdev
    boost
    glm
    libGL
    vulkan-headers
    libxkbcommon
    pixman
    libdrm
    libinput
    xcbutilwm
    cairo
    pango
    librsvg
    libxml2
  ];

  mesonFlags = [ "-Dwayfire_shadows=true" ];

  meta = {
    description = "Additional Wayfire plugins, including window shadows";
    homepage = "https://github.com/WayfireWM/wayfire-plugins-extra";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
  };
}
