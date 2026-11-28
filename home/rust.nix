# Stable Rust development environment shared by every host. Nightly compilers
# are project-scoped through the flake's Fenix dev shells, never rustup or a
# second global toolchain.
{
  lib,
  pkgs,
  nixpkgs-nextest,
  ...
}:
let
  inherit (pkgs.stdenv.hostPlatform) system;
  nextest = nixpkgs-nextest.legacyPackages.${system}.cargo-nextest;
  minimumNextest = "0.9.150";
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

    # Native build essentials and the existing build-performance tools.
    gcc
    pkg-config
    binutils
    sccache
    mold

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
    cargo-llvm-cov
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
    cargo-release

    # General development, network and cloud-storage clients.
    hyperfine
    just
    watchexec
    tokei
    rclone
    nfs-utils
  ];
}
