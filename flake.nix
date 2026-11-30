{
  description = "desu.re NixOS configuration: server, laptop and desktop hosts";
  inputs = {
    # unstable: laptop, desktop and the disposable CI runners.
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    # stable: the always-on server (desu). Track the NixOS release branch, not a
    # tag, so it keeps receiving fixes; bump it deliberately at a release.
    nixpkgs-stable.url = "github:NixOS/nixpkgs/nixos-26.05";
    # Only the fixed Nextest package is taken from this later revision. Both host
    # channels otherwise stay independent (RUSTSEC-2026-0412).
    nixpkgs-nextest.url = "github:NixOS/nixpkgs/ec6f7c48c75737d92c604970d30250b2611fd2a1";
    # Server-only application packages. Stable Zipline is marked insecure and
    # stable OxiCloud predates required auth/storage fixes; the OS stays stable.
    nixpkgs-apps.url = "github:NixOS/nixpkgs/78cc855faf4382e44b781c23bf9f456b924ef0e2";
    # Project dev shells use complete, matching stable/nightly toolchains. The
    # global profile deliberately remains on Nixpkgs' stable Rust packages.
    crane.url = "github:ipetkov/crane/32daa78aa882b7a43c508d1d5a5ad18a7968d731"; # v0.24.0
    fenix = {
      url = "github:nix-community/fenix/609e13405ef28bce28bde1715bed15f6585e8ef5";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    ironbar = {
      url = "github:blockgameentity/ironbar";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.crane.follows = "crane";
    };
    nix-darwin = {
      url = "github:nix-darwin/nix-darwin/master";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Home Manager supplies the universal user profile (shell, prompt, git) for
    # every NixOS host; see modules/base.nix. It is pinned per channel because a
    # Home Manager release only supports its matching nixpkgs release.
    home-manager = {
      url = "github:nix-community/home-manager/master";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    home-manager-stable = {
      url = "github:nix-community/home-manager/release-26.05";
      inputs.nixpkgs.follows = "nixpkgs-stable";
    };
    # Chaotic-Nyx: CachyOS kernels and packages. The branch is the unstable one
    # (nyxpkgs-unstable), and its `nixosModules.default` is the unstable flavour,
    # so only hosts on the unstable channel import modules/cachyos.nix.
    chaotic.url = "github:chaotic-cx/nyx/nyxpkgs-unstable";
    # Application flakes keep their own service contract; the server does not
    # duplicate container/env/volume definitions. They build against unstable
    # regardless of which channel the host that imports their module runs.
    ttml = {
      url = "github:blockgameentity/ttml-fixer";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    spar = {
      url = "github:O-Blocken/tilbuds-bot";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # cheesetool reseed server (nixosModules.reseed), for the server. PRIVATE repo:
    # every machine that evaluates this flake (desktop, laptop, server, CI) needs a
    # GitHub token in nix `access-tokens`; see docs/cheesetool-reseed.md.
    cheesetool = {
      # The flake lives on this branch only (not on main yet); merge it, then drop ?ref.
      url = "github:blockgameentity/cheesetool?ref=plan/vapor-forge-windows-host";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Yapfast: native Discord client (Rust), for the workstations. No `follows`:
    # its flake pins its own nixpkgs and Rust toolchain (rust-toolchain.toml via
    # rust-overlay), and building it against unstable is untested upstream.
    # Compiled from source; there is no binary cache for it.
    yapfast.url = "github:yapfast/yapfast";
    # GTK4 file manager used by both Wayfire workstations.
    strata = {
      url = "github:lgse/strata/ed544cf3bbb3968299ed8223148a65823739d48f"; # v1.2.2
      inputs.nixpkgs.follows = "nixpkgs";
    };
    tsgo.url = "github:Effect-TS/tsgo";
    # Private, and in its own org: needs a second `access-tokens` entry (see above).
    renai.url = "github:desu-renai/renai";
    # InvokeAI (image generation), built from upstream's uv.lock: see
    # packages/invokeai/. A path input so it versions with this repo; the flake is
    # self-contained and can move to its own repo unchanged. No `follows`: it pins
    # the nixpkgs its CUDA/pnpm hashes were produced against, and its closure is
    # independent of the system's.
    invokeai.url = "path:./packages/invokeai";
    # Lig: IDE-style terminal autocomplete (fish/zsh/bash/nu popup).
    lig = {
      url = "github:KevenGoncalves/lig";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };
  outputs =
    {
      self,
      nixpkgs,
      nixpkgs-stable,
      nixpkgs-nextest,
      nixpkgs-apps,
      fenix,
      crane,
      ironbar,
      nix-darwin,
      home-manager,
      home-manager-stable,
      chaotic,
      ttml,
      spar,
      cheesetool,
      yapfast,
      tsgo,
      renai,
      strata,
      invokeai,
      lig,
      ...
    }:
    let
      # A channel pairs a nixpkgs with the Home Manager that supports it.
      channels = {
        unstable = {
          pkgs = nixpkgs;
          hm = home-manager;
        };
        stable = {
          pkgs = nixpkgs-stable;
          hm = home-manager-stable;
        };
      };
      # One directory per machine under ./hosts. mkHost wires in the shared
      # baseline, the generated hardware description and the host's own choices,
      # so adding a machine is a single line in nixosConfigurations below.
      mkHost =
        {
          hostName,
          channel ? "unstable",
          system ? "x86_64-linux",
          modules ? [ ],
        }:
        let
          ch = channels.${channel};
        in
        ch.pkgs.lib.nixosSystem {
          inherit system;
          specialArgs = {
            inherit
              ttml
              spar
              cheesetool
              chaotic
              yapfast
              tsgo
              renai
              ironbar
              strata
              invokeai
              lig
              nixpkgs-nextest
              nixpkgs-apps
              ;
          };
          modules = [
            ./modules/base.nix
            ch.hm.nixosModules.home-manager
            ./hosts/${hostName}/hardware-configuration.nix
            ./hosts/${hostName}/configuration.nix
          ]
          ++ modules;
        };
    in
    {
      # mkHost is exposed so a host can be evaluated ad hoc, e.g.
      #   nix eval --impure --expr '(builtins.getFlake "./.").lib.mkHost { hostName = "laptop"; }'
      lib.mkHost = mkHost;

      nixosConfigurations.ci-guest = nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        modules = [ ./ci/guest.nix ];
      };
      packages.x86_64-linux = {
        ci-guest = self.nixosConfigurations.ci-guest.config.system.build.image;
        tiered-storage = nixpkgs.legacyPackages.x86_64-linux.callPackage ./packages/tiered-storage { inherit crane; pkgs = nixpkgs.legacyPackages.x86_64-linux; };
      };

      devShells.x86_64-linux =
        let
          pkgs = nixpkgs.legacyPackages.x86_64-linux;
          rust = fenix.packages.x86_64-linux;
          mkToolchain =
            channel:
            rust.combine (
              with channel;
              [
                cargo
                rustc
                rust-src
                clippy
                rustfmt
                llvm-tools
              ]
            );
          stable = mkToolchain rust.stable;
          nightly = mkToolchain rust.latest;
          common = with pkgs; [
            gcc
            pkg-config
            mold
            sccache
            cargo-deny
            cargo-about
            cargo-hack
          ];
          mkRustShell =
            toolchain: extra:
            pkgs.mkShell {
              packages = common ++ [ toolchain ] ++ extra;
              RUST_SRC_PATH = "${toolchain}/lib/rustlib/src/rust/library";
              LLVM_COV = "${toolchain}/lib/rustlib/x86_64-unknown-linux-gnu/bin/llvm-cov";
              LLVM_PROFDATA = "${toolchain}/lib/rustlib/x86_64-unknown-linux-gnu/bin/llvm-profdata";
            };
        in
        let
          stableShell = mkRustShell stable [ nixpkgs-nextest.legacyPackages.x86_64-linux.cargo-nextest ];
          nightlyShell = mkRustShell nightly (with pkgs; [ cargo-udeps cargo-expand cargo-public-api ]);
          coverageShell = mkRustShell stable [ pkgs.cargo-llvm-cov ];
        in
        rec {
          stable = stableShell;
          nightly = nightlyShell;
          coverage = coverageShell;
          default = stable;
        };
      darwinConfigurations.ci-mac = nix-darwin.lib.darwinSystem {
        modules = [ ./hosts/mac/configuration.nix ];
      };
      nixosModules.disposable-runners = import ./modules/ci-runners.nix;
      nixosConfigurations.desu = mkHost {
        hostName = "desu";
        # Long-lived server: stable channel. Laptop/desktop stay on the default
        # (unstable).
        channel = "stable";
        modules = [
          ./modules/ci-runners.nix
          { services.disposableRunners.image = "${self.packages.x86_64-linux.ci-guest}/ci-guest.qcow2"; }
        ];
      };
      # Workstations on the default (unstable) channel. Both hardware files are
      # committed with a btrfs subvolume layout (laptop adds LUKS), so these
      # evaluate here; the first install on each machine still needs its own
      # partitioning run (see README "Partitioning with btrfs subvolumes").
      nixosConfigurations.laptop = mkHost { hostName = "laptop"; };
      nixosConfigurations.desktop = mkHost { hostName = "desktop"; };

      # Cheap CI gates. Assertions stay ON, deliberately: they are the cheapest
      # thing that can catch a configuration that would refuse to install, and they
      # already have - `services.displayManager.defaultSession = "wayfire"` without
      # the matching `services.displayManager.sessionPackages` failed an assertion
      # that `nixos-install` would have hit, while a local check that forced
      # `assertions = [ ]` reported success. Do not reintroduce that wrapper.
      #
      # The deployment gates do not need masking: `hosts/desu/local.nix` supplies
      # their non-secret shape and `scripts/preflight.py` enforces real values
      # before an install. If a gate fires here, the config is wrong, not the check.
      checks.x86_64-linux =
        let
          pkgs = nixpkgs.legacyPackages.x86_64-linux;
          hosts = [
            "desu"
            "desktop"
            "laptop"
          ];
          # Evaluate every host, not just the server: a laptop-only change used to
          # be caught by nothing but the slower `nix flake check` path.
          evaluated = map (name: {
            inherit name;
            drvPath = self.nixosConfigurations.${name}.config.system.build.toplevel.drvPath;
          }) hosts;
        in
        {
          tiered-storage-tests =
            pkgs.runCommand "tiered-storage-tests"
              { nativeBuildInputs = [ pkgs.rustc pkgs.cargo pkgs.gcc pkgs.rustfmt pkgs.clippy pkgs.cargo-deny ]; }
              ''
                cp -r ${./services/tiered-storage} crate
                chmod -R u+w crate
                cd crate
                export CARGO_HOME=$TMPDIR/cargo-home
                mkdir -p $CARGO_HOME
                cp ${self.packages.x86_64-linux.tiered-storage.cargoArtifacts.cargoVendorDir}/config.toml $CARGO_HOME/config.toml
                cargo fmt --check
                cargo clippy --all-targets --all-features --offline -- -D warnings
                cargo test --offline
                touch $out
              '';
          nextest-security =
            let
              nextest = nixpkgs-nextest.legacyPackages.x86_64-linux.cargo-nextest;
            in
            pkgs.runCommand "nextest-security"
              {
                nativeBuildInputs = [ nextest ];
                requiredVersion = "0.9.150";
              }
              ''
                version=$(cargo-nextest --version | ${pkgs.gnused}/bin/sed -n 's/^cargo-nextest \([0-9.]*\).*/\1/p')
                test -n "$version"
                ${pkgs.python3}/bin/python3 - "$version" "$requiredVersion" <<'PY'
                import sys
                def version(value):
                    return tuple(int(part) for part in value.split('.'))
                if version(sys.argv[1]) < version(sys.argv[2]):
                    raise SystemExit(f"vulnerable cargo-nextest {sys.argv[1]}; need >= {sys.argv[2]}")
                print(f"cargo-nextest {sys.argv[1]} is not in the RUSTSEC-2026-0412 affected range")
                PY
                cargo-nextest --version > $out
              '';
          preflight-tests =
            pkgs.runCommand "preflight-tests"
              {
                nativeBuildInputs = [ pkgs.python3 ];
              }
              ''
                cp -r ${./scripts} scripts
                cd scripts
                python3 -m unittest -v test_preflight test_public_secrets test_storage
                touch $out
              '';
          storage-benchmark-tests =
            pkgs.runCommand "storage-benchmark-tests"
              { nativeBuildInputs = [ pkgs.python3 ]; }
              ''
                cp -r ${./benchmarks/storage} suite
                cd suite
                python3 -m unittest -v test_run
                touch $out
              '';
          runner-tests =
            pkgs.runCommand "runner-tests"
              {
                nativeBuildInputs = [ pkgs.python3 ];
              }
              ''
                cp -r ${./ci} ci
                cd ci
                python3 -m unittest -v test_controller
                touch $out
              '';
          hosting-eval =
            let
              system = nixpkgs-stable.lib.nixosSystem {
                system = "x86_64-linux";
                specialArgs = { inherit nixpkgs-apps; };
                modules = [ ./modules/hosting-eval.nix ];
              };
            in
            pkgs.runCommand "hosting-eval" { } ''
              echo ${builtins.unsafeDiscardStringContext system.config.system.build.toplevel.drvPath} > $out
            '';
          config-eval = pkgs.runCommand "nixos-config-eval" { } ''
            # Discard the string context: this check proves each configuration
            # evaluates, without pulling the whole NixOS system into its closure.
            cat > $out <<EOF
            ${pkgs.lib.concatMapStringsSep "\n" (
              h: "${h.name}: ${builtins.unsafeDiscardStringContext h.drvPath}"
            ) evaluated}
            EOF
          '';
        };
    };
}
