# Stable Rust development environment shared by every host. Nightly compilers
# are project-scoped through the flake's Fenix dev shells, never rustup or a
# second global toolchain.
{
  lib,
  pkgs,
  nixpkgs-nextest,
  osConfig ? { },
  ...
}:
let
  inherit (pkgs.stdenv.hostPlatform) system;
  pinned = nixpkgs-nextest.legacyPackages.${system};
  nextest = pinned.cargo-nextest;
  minimumNextest = "0.9.150";
  # nixos-26.05 ships cargo-release 1.1.7, which needs rustc 1.97, with rustc
  # 1.95, so it fails to build on the stable server. Take the pinned (cached)
  # build there until the stable channel's compiler catches up.
  cargoRelease =
    if lib.versionOlder pkgs.rustc.version "1.97" then pinned.cargo-release else pkgs.cargo-release;
in
{
  assertions = [
    {
      assertion = lib.versionAtLeast nextest.version minimumNextest;
      message = "cargo-nextest ${nextest.version} is affected by RUSTSEC-2026-0412; use ${minimumNextest} or newer";
    }
  ];

  programs.helix.extraPackages = [ pkgs.rust-analyzer ];

  # rust-analyzer uses this for standard-library sources. cargo-llvm-cov's
  # matching LLVM tools are supplied by the coverage dev shell, where the
  # compiler and tools cannot drift apart.
  home.sessionVariables.RUST_SRC_PATH = "${pkgs.rustPlatform.rustLibSrc}/library";

  home.packages = with pkgs; [
    # Official stable toolchain (Nixpkgs packages, not rustup).
    cargo
    rustc
    rustfmt
    clippy
    rust-analyzer

    # Native build essentials and the existing build-performance tools. The
    # GNU compiler, binutils and mold are Linux-only (below): on macOS the
    # Xcode Command Line Tools' clang and ld are the native linker, and gcc
    # would shadow `cc`.
    pkg-config
    # On NixOS the fleet's sccache, built with distributed compiling (`hub
    # build`, modules/hub-fleet.nix): one version on every machine, since the
    # dist protocol must match. Elsewhere (the Mac) the plain one.
    (osConfig.desu.hubFleet.sccache or sccache)

    # Development, dependency review and correctness.
    bacon
    cargo-edit
    cargo-expand
    cargo-generate
    cargo-modules
    cargo-deny
    cargo-udeps
    cargo-about
    nextest
    (callPackage ../packages/cargo-llvm-cov.nix { })
    cargo-hack
    cargo-mutants

    # Code size, generated code and profiling.
    cargo-bloat
    cargo-flamegraph
    cargo-show-asm
    cargo-llvm-lines
    critcmp

    # API compatibility and releases.
    cargo-semver-checks
    cargo-public-api
    cargo-msrv
    cargoRelease

    # General development, network and cloud-storage clients.
    hyperfine
    just
    watchexec
    tokei
    rclone
  ]
  ++ lib.optionals pkgs.stdenv.hostPlatform.isLinux [
    gcc
    binutils
    mold
    nfs-utils # macOS ships its own mount_nfs
  ];
}
