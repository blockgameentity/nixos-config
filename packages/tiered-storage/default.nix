{ lib, crane, pkgs }:
let
  system = "x86_64-linux";
  craneLib = crane.mkLib pkgs;
  src = craneLib.cleanCargoSource ../../services/tiered-storage;
  commonArgs = {
    inherit src;
    strictDeps = true;
    cargoBuildCommand = "cargo build --release --features gdrive";
  };
  cargoArtifacts = craneLib.buildDepsOnly commonArgs;
in
craneLib.buildPackage (commonArgs // {
  inherit cargoArtifacts;
  doCheck = true;
  cargoTestCommand = "cargo test --features gdrive";
  meta = {
    description = "Experimental encrypted blob-tiering core; not integrated with OxiCloud";
    license = lib.licenses.agpl3Plus;
    platforms = [ system ];
  };
})
