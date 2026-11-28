# Rust development

The shared Home Manager profile installs one stable Nixpkgs Rust toolchain, the selected Cargo
extensions, a C compiler/linker and `rust-analyzer`. Helix finds `rust-analyzer` on `PATH` and
`RUST_SRC_PATH` points at that toolchain's standard-library sources. Do not install rustup into
this profile or add a second global Cargo/rustc.

Nextest comes from a separately locked Nixpkgs revision, not from a channel-wide server upgrade.
The locked package is 0.9.151, which fixes RUSTSEC-2026-0412 / GHSA-vc25-qg58-w57c (affected:
0.9.125 through 0.9.149; fixed: 0.9.150 and later). `checks.nextest-security` evaluates, builds
and executes that exact package and rejects older versions. Review the RustSec database on future
updates: <https://rustsec.org/advisories/RUSTSEC-2026-0412>.

## Project toolchains

From this repository, enter a shell with `nix develop .#stable`, `.#nightly` or `.#coverage`.
Copy the relevant `devShells` pattern into a project's own flake and lock it with the project;
this keeps compiler upgrades and caches project-specific. Fenix supplies matching components,
including `rust-src`, Clippy, rustfmt and LLVM tools in the coverage shell. Standalone Nixpkgs
Cargo does **not** provide `cargo +nightly`.

```console
cargo nextest run                 # unit/integration tests
cargo test --doc                  # Nextest does not run doctests
cargo llvm-cov nextest --lcov --output-path lcov.info   # in .#coverage
cargo hack nextest run --feature-powerset --no-dev-deps
cargo +nightly udeps --all-targets                       # only inside a rustup toolchain
cargo udeps --all-targets                                # in .#nightly
cargo expand                                             # in .#nightly when expansion requires it
cargo public-api diff ..HEAD                             # nightly toolchain in .#nightly
```

`cargo-udeps` remains the compiler-assisted unused-dependency analyzer. `cargo-deny check` covers
normal advisories, bans, sources and license policy; `cargo about generate` produces attribution.
Keep audit/auditable, fuzzing, vet, insta, dist, Miri, Kani, embedded/cross tools and instrumentation
libraries in project shells or dependencies. Use Criterion plus `critcmp` for Rust microbenchmarks,
`hyperfine` for command benchmarks, and Crane for Nix-native project dependency caching.

## sccache, mold and profiling

The existing Cargo config retains `rustc-wrapper = "sccache"` and mold only for
`x86_64-unknown-linux-gnu`. Target-specific configuration avoids forcing mold onto other targets;
procedural macros still build and execute for the host. For another target, select its linker in
the project instead of reusing that GNU triple.

Do not globally disable incremental compilation: sccache caches fresh compiler invocations, while
incremental compilation avoids work locally. Compare a clean cold build, an incremental source edit
and a cache-cleared build with the same toolchain; keep the mode that wins for the project. Remote
and coverage builds should use separate target directories because instrumentation and compiler
changes otherwise contaminate comparisons.

`cargo flamegraph` uses Linux `perf_event_open`. Check `perf_event_paranoid`, LSM policy and the
actual error before changing anything. Prefer a one-shot, explicitly scoped performance-monitoring
exception in a disposable VM or a privileged profiling command; do not globally set
`kernel.perf_event_paranoid = -1` or grant every user access to kernel profiling. Build with debug
symbols and frame pointers appropriate to the profiler rather than treating release defaults as a
profiling configuration.

## Optional encrypted vaults

Both locked Nixpkgs channels contain `cryptomator-cli` 0.6.2 with a named maintainer. It is useful
for interoperability with existing Cryptomator vaults, but it adds a Java runtime and does not
replace rclone crypt for the planned server-side object tier. It is therefore not installed
universally; add it to a user/project profile only when vault compatibility is needed.
