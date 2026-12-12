# mutq: queue cargo-mutants passes on the server and open a PR with the test
# fixes Claude Code makes (docs/mutq.md). home/mutq.nix wraps it per host.
{
  lib,
  rustPlatform,
}:
rustPlatform.buildRustPackage {
  pname = "mutq";
  version = "0.1.0";
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./Cargo.toml
      ./Cargo.lock
      ./src
    ];
  };
  cargoLock.lockFile = ./Cargo.lock;
  meta = {
    description = "Queue cargo-mutants passes on the server and open a PR with the test fixes";
    mainProgram = "mutq";
  };
}
