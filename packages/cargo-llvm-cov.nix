# cargo-llvm-cov 0.9.4 without its issue520 test, which expects a `run` folder
# from cargo's unstable build-dir layout that cargo 1.100 does not create. Only
# the test's own setup fails. Other versions stay as nixpkgs (and its cache) has
# them; delete this file once 0.9.4 is gone.
{ cargo-llvm-cov }:
if cargo-llvm-cov.version == "0.9.4" then
  cargo-llvm-cov.overrideAttrs (old: {
    checkFlags = (old.checkFlags or [ ]) ++ [ "--skip=issue520" ];
  })
else
  cargo-llvm-cov
