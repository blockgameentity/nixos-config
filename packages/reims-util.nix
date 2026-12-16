# reims-util (github.com/steelbrain/reims-util): makes the OpenCore image and downloads
# the macOS installers for the golden macOS CI image (docs/macos-ci.md). Needs Rust
# 1.98.1 or later, so it builds on the workstations' channel: `nix run .#reims-util`.
{ lib, rustPlatform, fetchFromGitHub }:
rustPlatform.buildRustPackage {
  pname = "reims-util";
  version = "0.1.0-unstable-2026-12-14";
  src = fetchFromGitHub {
    owner = "steelbrain";
    repo = "reims-util";
    rev = "fbf681d0a988c1fa738de897bc6c75c8158a99ab";
    hash = "sha256-gJ434pjzgfT/3kGEcGGki0kLxVgFWPdlSvmHVT+ofR0=";
  };
  cargoHash = "sha256-0Yo/VPiPvM6MXA9OIT54hTA25+IBaxCOZ72VGKxv6+8=";
  # These two look for /bin/mkdir, which the build sandbox lacks.
  checkFlags = [
    "--skip=installer::tests::install_script_runs_without_dirname_or_zsh"
    "--skip=installer::tests::install_script_picks_a_volume_it_can_install_onto"
  ];
  meta.mainProgram = "reims-util";
}
