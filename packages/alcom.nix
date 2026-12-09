{
  aws-lc,
  cargo-about,
  cargo-tauri,
  fetchFromGitHub,
  fetchNpmDeps,
  glib-networking,
  lib,
  libsoup_3,
  makeBinaryWrapper,
  nodejs,
  npmHooks,
  openssl,
  pkg-config,
  rustPlatform,
  sqlite,
  stdenv,
  tzdata,
  webkitgtk_4_1,
  wrapGAppsHook4,
}:
let
  subdir = "vrc-get-gui";
in
rustPlatform.buildRustPackage (finalAttrs: {
  pname = "alcom";
  version = "1.2.0-beta.6";
  src = fetchFromGitHub {
    owner = "vrc-get";
    repo = "vrc-get";
    tag = "gui-v${finalAttrs.version}";
    hash = "sha256-jM20AybgMKm77HwxTX+TSyy65gV7U0vd3CxBhJxMYBo=";
  };

  nativeBuildInputs = [
    cargo-about
    cargo-tauri.hook
    nodejs
    npmHooks.npmConfigHook
    wrapGAppsHook4
    pkg-config
  ];

  buildInputs = [
    aws-lc
    openssl
    sqlite
  ]
  ++ lib.optionals stdenv.hostPlatform.isLinux [
    glib-networking
    libsoup_3
    makeBinaryWrapper
    webkitgtk_4_1
  ];

  cargoHash = "sha256-aSvnZWUuSQZVw+loJY3cCXtA/aLQcbkTOR9kFf5+5VA=";
  buildFeatures = [ "no-self-updater" ];
  # 1.2.0-beta.6 pairs the tauri crate 2.12.7 with @tauri-apps/api 2.13.0.
  # Upstream's releases are built by `cargo xtask build-alcom`, which does not
  # run tauri-cli's version check, so their published binaries carry the same
  # pair; skip the check to build what upstream ships.
  tauriBuildFlags = [ "--ignore-version-mismatches" ];
  buildAndTestSubdir = subdir;

  # logging::tests::rfc3339_micros_format formats a time in Asia/Tokyo and needs
  # a time-zone database, which the build sandbox does not have.
  preCheck = ''
    export TZDIR=${tzdata}/share/zoneinfo
  '';

  postInstall = ''
    install -Dm644 ${subdir}/icons/icon.png $out/share/icons/hicolor/512x512/apps/ALCOM.png
    for size in 32x32 64x64 128x128 128x128@2x; do
      install -Dm644 ${subdir}/icons/$size.png $out/share/icons/hicolor/''${size%x}/apps/ALCOM.png
    done
  '';

  npmDeps = fetchNpmDeps {
    name = "${finalAttrs.pname}-${finalAttrs.version}-npm-deps";
    inherit (finalAttrs) src;
    sourceRoot = "${finalAttrs.src.name}/${subdir}";
    hash = "sha256-U60iBnOpDi+Il+G8dWQ1PyAwI4xu412J8PbJXyyam6g=";
  };
  npmRoot = subdir;

  meta = {
    description = "Experimental GUI application to manage VRChat Unity Projects";
    homepage = "https://github.com/vrc-get/vrc-get";
    license = lib.licenses.mit;
    maintainers = with lib.maintainers; [
      Scrumplex
      ImSapphire
    ];
    broken = stdenv.hostPlatform.isDarwin;
    mainProgram = "ALCOM";
  };
})
