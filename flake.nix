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
    # Server-only application packages. Stable Zipline is marked insecure; the OS
    # stays stable.
    nixpkgs-apps.url = "github:NixOS/nixpkgs/23bf3288d87fd6d46b0f2ef6e7050b770839f5d6";
    # Crane is only here so ironbar builds against one pinned copy (follows).
    crane.url = "github:ipetkov/crane/32daa78aa882b7a43c508d1d5a5ad18a7968d731"; # v0.24.0
    # Project dev shells use complete, matching stable/nightly toolchains. The
    # global profile deliberately remains on Nixpkgs' stable Rust packages.
    fenix = {
      url = "github:nix-community/fenix/66700cdbbb2ce4ba0009665bcb008f4525d4aaf2";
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
    # NixOS-WSL: the WSL2 boot/init integration for the `wsl` host (Windows side
    # of the desktop's dual boot). Follows unstable, the workstation channel.
    nixos-wsl = {
      url = "github:nix-community/NixOS-WSL";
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
    # ame, the live wallpaper (docs/ame.md, home/ame.nix): its own repo and
    # flake, built against this nixpkgs.
    ame = {
      url = "github:blockgameentity/ame";
      inputs.nixpkgs.follows = "nixpkgs";
    };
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
      url = "github:blockgameentity/cheesetool?ref=main";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Keep each app's own nixpkgs and Rust toolchain to match its upstream build.
    icebreak.url = "github:desicebreak/icebreak";
    mirrordweller.url = "github:blockgameentity/mirrordweller";
    # GTK4 file manager used by both Wayfire workstations.
    strata = {
      url = "github:lgse/strata/bdd56a345c6bf255aa4078e33f67106e7b21994d"; # v1.5.0
      inputs.nixpkgs.follows = "nixpkgs";
    };
    tsgo.url = "github:Effect-TS/tsgo";
    # The packages maintained outside nixpkgs (alcom, ame, hub, limusic,
    # wayfire master): github.com/blockgameentity/pkgs, cached at nix.desu.re.
    # Its overlay puts them under pkgs.desu on every host (desuPkgsOverlay).
    desmonika = { url = "github:blockgameentity/desmonika"; flake = false; };
    hub-src = { url = "github:blockgameentity/hub"; flake = false; };
    desu-pkgs = {
      url = "github:blockgameentity/pkgs";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.ame.follows = "ame";
      inputs.icebreak.follows = "icebreak";
    };
    # Declarative partitioning: new machines are installed from the desktop with
    # nixos-anywhere (hosts/worker/disk.nix, docs/hub.md).
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Prebuilt nix-index database (weekly), for comma: `, cowsay hi` runs a
    # program from nixpkgs without installing it; also command-not-found.
    nix-index-database = {
      url = "github:nix-community/nix-index-database";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Lectica: Studica client (Rust, Rune UI), for the workstations. PRIVATE, in
    # the O-Blocken org like spar, so the same `access-tokens` entry covers it.
    # No `follows`: its flake pins its own nixpkgs and Rust toolchain
    # (rust-toolchain.toml via rust-overlay), like Icebreak. Built from source.
    lectica.url = "github:O-Blocken/lectica";
    # Private, and in its own org: needs a second `access-tokens` entry (see above).
    renai.url = "github:desu-renai/renai";
    # Loads packages/invokeai (see `invokeai` in outputs) through that flake's
    # own lock. Not a flake: it is only Nix code.
    flake-compat = {
      url = "github:NixOS/flake-compat/ff81ac966bb2cae68946d5ed5fc4994f96d0ffec"; # v1.1.0
      flake = false;
    };
    # Lig: IDE-style terminal autocomplete (fish/zsh/bash/nu popup).
    lig = {
      url = "github:KevenGoncalves/lig";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # ren: one config, three OSes (`ren switch` on NixOS, nix-darwin and native
    # Windows), with a hub of own commands; its Home Manager module is in
    # home/shared.nix. Public. Same fenix and crane pins as here.
    ren = {
      url = "github:desu-renai/ren";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.fenix.follows = "fenix";
      inputs.crane.follows = "crane";
    };
    # Proton RTSP + GE native-Wayland patches, as a Steam compatibility tool
    # (modules/graphical.nix). Prebuilt release tarball; nothing is compiled.
    # Deployment (docs/deploy.md). comin: the servers pull the `deploy` branch,
    # which Desmonika moves to each commit of main that passed CI. deploy-rs:
    # push a build from a workstation now, rolled back if the host stops
    # answering.
    comin = {
      url = "github:nlewo/comin";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    deploy-rs = {
      url = "github:serokell/deploy-rs";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    proton-rtsp-wayland-ge = {
      url = "github:Go08er/Proton-RTSP-Wayland-GE/v11.1.0-beta.4";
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
      crane,
      fenix,
      ironbar,
      ame,
      nix-darwin,
      nixos-wsl,
      home-manager,
      home-manager-stable,
      chaotic,
      ttml,
      spar,
      cheesetool,
      icebreak,
      mirrordweller,
      lectica,
      desu-pkgs,
      desmonika,
      hub-src,
      disko,
      nix-index-database,
      tsgo,
      renai,
      strata,
      flake-compat,
      lig,
      ren,
      proton-rtsp-wayland-ge,
      comin,
      deploy-rs,
      ...
    }:
    let
      # InvokeAI (image generation), built from upstream's uv.lock: see
      # packages/invokeai/. It versions with this repo but is deliberately not a
      # flake input: Lix (the Mac's Nix) rejects relative `path:` inputs in
      # flake.lock, and it locks every input before evaluating any output, so a
      # desktop-only input broke the Mac too. flake-compat evaluates the flake
      # from its own packages/invokeai/flake.lock, and only when the desktop
      # forces it. Its nixpkgs is the one its CUDA/pnpm hashes were produced
      # against, so its closure stays independent of the system's.
      # `src` is an attrset so flake-compat imports the tree in place: given a
      # bare path it interpolates it ("${src}"), and `nix flake check --no-build`
      # evaluates read-only, so that store path is never written and the import
      # fails with "path ... is not valid" on any machine that lacks it (CI).
      invokeai = (import flake-compat { src = { outPath = ./packages/invokeai; }; }).defaultNix;
      # pkgs.desu.<name> everywhere, Home Manager included (useGlobalPkgs).
      fleetOverlay = final: prev: {
        desmonika = final.callPackage (desmonika + "/package.nix") { };
        desu = prev.desu // { hub = final.callPackage (hub-src + "/package.nix") { }; }
          // nixpkgs.lib.optionalAttrs (final.stdenv.hostPlatform.system == "x86_64-linux") {
            inherit (self.packages.x86_64-linux) icebreak mirrordweller;
          };
        # The CLI from the same deploy-rs as the activation in `deploy.nodes`.
        deploy-rs = deploy-rs.packages.${final.stdenv.hostPlatform.system}.default or prev.deploy-rs;
      };
      desuPkgsOverlay = { nixpkgs.overlays = [ desu-pkgs.overlays.default fleetOverlay ]; };
      # Leave HTTP slots for metadata while downloading independent store paths.
      nixDownloads = {
        nix.settings = {
          http-connections = 40;
          max-substitution-jobs = 24;
        };
      };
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
              ame
              spar
              cheesetool
              chaotic
              lectica
              desu-pkgs
              tsgo
              renai
              ironbar
              strata
              invokeai
              lig
              ren
              proton-rtsp-wayland-ge
              comin
              nixos-wsl
              nixpkgs-nextest
              nixpkgs-apps
              ;
            # windows-apps.exe for the WSL host (hosts/wsl, home/windows.nix).
            windowsApps = self.packages.x86_64-linux.windows-apps;
            # Unstable nixpkgs, for the odd package a stable host wants newer
            # (Claude Code on the server, hosts/desu/configuration.nix).
            nixpkgs-unstable = nixpkgs;
          };
          modules = [
            ./modules/base.nix
            ch.hm.nixosModules.home-manager
            nix-index-database.nixosModules.nix-index
            desuPkgsOverlay
            nixDownloads
            { programs.nix-index-database.comma.enable = true; }
            ./hosts/${hostName}/hardware-configuration.nix
            ./hosts/${hostName}/configuration.nix
            # Record which commit is deployed (`nixos-version --configuration-revision`).
            # "-dirty" means it was built from uncommitted changes: commit first.
            { system.configurationRevision = self.rev or self.dirtyRev or "unknown"; }
          ]
          ++ modules;
        };
      # The macOS counterpart of mkHost: nix-darwin with modules/darwin.nix as
      # the baseline and the same universal Home Manager profile. Unstable
      # channel only (no stable nix-darwin pin).
      mkDarwin =
        {
          hostName,
          system ? "aarch64-darwin",
          modules ? [ ],
        }:
        nix-darwin.lib.darwinSystem {
          specialArgs = { inherit lig ren renai nixpkgs-nextest; };
          modules = [
            ./modules/darwin.nix
            home-manager.darwinModules.home-manager
            desuPkgsOverlay
            nixDownloads
            ./hosts/${hostName}/configuration.nix
            {
              nixpkgs.hostPlatform = system;
              # `darwin-version --configuration-revision`; "-dirty" as on NixOS.
              system.configurationRevision = self.rev or self.dirtyRev or null;
            }
          ]
          ++ modules;
        };
    in
    {
      # mkHost is exposed so a host can be evaluated ad hoc, e.g.
      #   nix eval --impure --expr '(builtins.getFlake "./.").lib.mkHost { hostName = "laptop"; }'
      lib.mkHost = mkHost;

      # deploy-rs (docs/deploy.md): `deploy -s .#desu` from a workstation builds
      # locally, copies the closure over Tailscale SSH (root) and activates it.
      # Magic rollback: if the new system cannot confirm over a fresh SSH
      # connection within 30 s (networking, Tailscale or sshd broken), the host
      # reverts by itself. The usual way is comin pulling `deploy`
      # (modules/deploy.nix); this is for trying a change before it lands.
      deploy.nodes = nixpkgs.lib.genAttrs [ "desu" "worker" ] (name: {
        hostname = name;
        sshUser = "root";
        user = "root";
        profiles.system.path = deploy-rs.lib.x86_64-linux.activate.nixos self.nixosConfigurations.${name};
      });

      nixosConfigurations.ci-guest = nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        modules = [ nixDownloads ./ci/guest.nix ];
      };
      packages.x86_64-linux =
        let
          # The workstations' channel; home/*.nix callPackage the same files.
          callPackage = nixpkgs.legacyPackages.x86_64-linux.callPackage;
        in
        {
          ci-guest = self.nixosConfigurations.ci-guest.config.system.build.image;
          # windows-apps.exe: the Windows app list with its apply/drift CLI
          # (docs/windows.md). The WSL host copies it to Windows; on a fresh
          # Windows install, where WSL itself is still missing,
          # `nix build .#windows-apps` here and copy result/bin/windows-apps.exe.
          windows-apps = callPackage ./packages/windows-apps { inherit crane fenix; };
          # Makes the golden macOS CI image's OpenCore and installer (docs/macos-ci.md).
          reims-util = callPackage ./packages/reims-util.nix { };
          # The packages in github.com/blockgameentity/pkgs (input desu-pkgs),
          # passed through: hub (docs/hub.md), ame (docs/ame.md), ...
          inherit (desu-pkgs.packages.x86_64-linux)
            alcom
            ame
            hub
            limusic
            ;
          icebreak = icebreak.packages.x86_64-linux.default;
          mirrordweller = callPackage ./packages/mirrordweller.nix { inherit mirrordweller; };
          # The installer USB (hosts/installer.nix): nix build .#installer-iso
          installer-iso = self.nixosConfigurations.installer.config.system.build.isoImage;
        };

      # The workstations and the Mac (`nix develop .#stable` there too).
      devShells = nixpkgs.lib.genAttrs [ "x86_64-linux" "aarch64-darwin" ] (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          inherit (pkgs) lib;
          rust = fenix.packages.${system};
          # The toolchain's own target directory, e.g. x86_64-unknown-linux-gnu.
          triple = pkgs.stdenv.hostPlatform.rust.rustcTarget;
          # GNU compiler and mold are Linux-only, as in home/rust.nix; macOS links
          # with the Xcode Command Line Tools.
          linuxOnly = lib.optional pkgs.stdenv.hostPlatform.isLinux;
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
          common =
            with pkgs;
            linuxOnly gcc
            ++ [ pkg-config ]
            ++ linuxOnly mold
            ++ [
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
              LLVM_COV = "${toolchain}/lib/rustlib/${triple}/bin/llvm-cov";
              LLVM_PROFDATA = "${toolchain}/lib/rustlib/${triple}/bin/llvm-profdata";
            };
        in
        let
          stableShell = mkRustShell stable [ nixpkgs-nextest.legacyPackages.${system}.cargo-nextest ];
          nightlyShell = mkRustShell nightly (with pkgs; [ cargo-udeps cargo-expand cargo-public-api ]);
          coverageShell = mkRustShell stable [ (pkgs.callPackage ./packages/cargo-llvm-cov.nix { }) ];
        in
        rec {
          stable = stableShell;
          nightly = nightlyShell;
          coverage = coverageShell;
          default = stable;
        }
      );
      darwinConfigurations.ci-mac = nix-darwin.lib.darwinSystem {
        modules = [
          ./hosts/mac/configuration.nix
          desuPkgsOverlay
          nixDownloads
        ];
      };
      # The corp MacBook Air: a workstation, not the CI runner above (docs/macos.md).
      darwinConfigurations.macbook = mkDarwin { hostName = "macbook"; };
      nixosModules.disposable-runners = {
        imports = [ ./modules/ci-runners.nix ];
        nixpkgs.overlays = [ (final: _: { desmonika = final.callPackage (desmonika + "/package.nix") { }; }) ];
      };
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
      # Always-on DDR3 worker, on stable like desu (docs/hub.md).
      nixosConfigurations.worker = mkHost {
        hostName = "worker";
        channel = "stable";
        modules = [ disko.nixosModules.disko ];
      };
      # The installer USB for new machines: root over SSH with the desktop's key.
      nixosConfigurations.installer = nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        modules = [ nixDownloads ./hosts/installer.nix ];
      };
      nixosConfigurations.laptop = mkHost { hostName = "laptop"; };
      nixosConfigurations.desktop = mkHost {
        hostName = "desktop";
        modules = [
          ./modules/ci-runners.nix
          { services.disposableRunners.image = "${self.packages.x86_64-linux.ci-guest}/ci-guest.qcow2"; }
        ];
      };
      # NixOS under WSL2 on the desktop's Windows install: a terminal-only dev box
      # on the workstation channel. NixOS-WSL is imported by the host itself, and
      # its hardware file is empty (hosts/README.md, "WSL host").
      nixosConfigurations.wsl = mkHost { hostName = "wsl"; };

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
            "worker"
            "wsl"
          ];
          # Evaluate every host, not just the server: a laptop-only change used to
          # be caught by nothing but the slower `nix flake check` path.
          evaluated = map (name: {
            inherit name;
            drvPath = self.nixosConfigurations.${name}.config.system.build.toplevel.drvPath;
          }) hosts;
        in
        {
          # packages/windows-apps: unit tests with the real list, Clippy on the
          # Windows target. The exe itself builds as packages.windows-apps.
          windows-apps-unit = self.packages.x86_64-linux.windows-apps.tests.unit;
          windows-apps-clippy = self.packages.x86_64-linux.windows-apps.tests.clippy;
          # ame: real frames rendered on lavapipe (CPU Vulkan), from its flake.
          ame-frames = ame.checks.x86_64-linux.frames;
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
          desktop-cooling-tests =
            pkgs.runCommand "desktop-cooling-tests" { nativeBuildInputs = [ pkgs.python3 ]; }
              ''
                cp ${./hosts/desktop/cpu_power.py} cpu_power.py
                cp ${./hosts/desktop/test_cpu_power.py} test_cpu_power.py
                python3 -B -m unittest -v test_cpu_power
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
          desmonika-tests = pkgs.callPackage (desmonika + "/package.nix") { };
          # desu's public services booted in a VM on desu's own channel
          # (tests/services.nix). Needs KVM.
          services = import ./tests/services.nix {
            pkgs = nixpkgs-stable.legacyPackages.x86_64-linux;
          };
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
