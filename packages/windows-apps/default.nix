# The Windows side of the desktop's dual boot, generated from apps.nix: a WinGet
# configuration for the winget/msstore tiers and the app list, both embedded in
# windows-apps.exe (`apply`, `drift`, `list`, `dsc`; the Rust crate in this
# directory). See docs/windows.md.
#
# The exe is cross-compiled for x86_64-pc-windows-gnu (fenix rust-std plus the
# mingw-w64 linker). The generated text stays in `passthru.text`, so
# `nix eval --raw /etc/nixos#windows-apps.text.dsc` checks it without a build.
{
  lib,
  pkgs,
  writeText,
  runCommand,
  crane,
  fenix,
}:
let
  inherit (import ./apps.nix)
    apps
    remove
    ignore
    ignoreKeys
    scoopBuckets
    ;

  bySource = source: lib.filterAttrs (_: a: a.source == source) apps;

  # The fields every script needs, with defaults filled in.
  normalized = lib.mapAttrs (
    key: a:
    let
      name = a.name or key;
    in
    {
      inherit key name;
      inherit (a) source;
      id = a.id or null;
      detect = a.detect or [ "^${lib.escapeRegex name}" ];
      paths = a.paths or [ ];
      note = a.note or null;
    }
    // lib.optionalAttrs (a.source == "scoop") (
      let
        parts = lib.splitString "/" a.id;
      in
      {
        bucket = builtins.elemAt parts 0;
        # Scoop keeps apps under their lower-cased manifest name.
        scoopName = lib.toLower (builtins.elemAt parts 1);
      }
    )
    // lib.optionalAttrs (a.source == "direct") {
      inherit (a) url sha256;
      args = a.args or "";
      elevated = a.elevated or false;
    }
  ) apps;

  # The removal list in the same shape; registry (MSI) entries unless scoop.
  normalizedRemove = lib.mapAttrsToList (
    key: a:
    let
      name = a.name or key;
      source = a.source or "registry";
    in
    {
      inherit key name source;
      detect = a.detect or [ "^${lib.escapeRegex name}" ];
      paths = [ ];
      note = a.note or null;
    }
    // lib.optionalAttrs (source == "scoop") {
      scoopName = lib.toLower (lib.last (lib.splitString "/" a.id));
    }
  ) remove;

  # A small YAML emitter: block style, every string double-quoted through
  # toJSON (a JSON string is a valid YAML scalar). Enough for this file and far
  # easier to read than the JSON lib.generators.toYAML produces.
  yaml =
    let
      scalar =
        v:
        if builtins.isString v then
          builtins.toJSON v
        else if builtins.isBool v then
          lib.boolToString v
        else if v == null then
          "null"
        else if v == [ ] then
          "[]"
        else if v == { } then
          "{}"
        else
          toString v;
      nested = v: (builtins.isAttrs v && v != { }) || (builtins.isList v && v != [ ]);
      # Units read top-down like winget's own samples; other keys stay sorted.
      first = [
        "resource"
        "id"
        "dependsOn"
        "directives"
      ];
      keys = v: lib.filter (k: v ? ${k}) first ++ lib.subtractLists first (builtins.attrNames v);
      go =
        indent: v:
        if builtins.isList v then
          lib.concatMapStrings (
            x:
            if nested x then
              "${indent}- " + lib.removePrefix "${indent}  " (go "${indent}  " x)
            else
              "${indent}- ${scalar x}\n"
          ) v
        else
          lib.concatMapStrings (
            k:
            let
              x = v.${k};
            in
            if nested x then "${indent}${k}:\n${go "${indent}  " x}" else "${indent}${k}: ${scalar x}\n"
          ) (keys v);
    in
    go "";

  # One WinGetPackage unit per winget/msstore app. Machine-wide installers get
  # securityContext elevated, so a non-elevated `winget configure` asks for UAC
  # once for all of them and the per-user ones run as the user.
  packageUnit = key: a: {
    resource = "Microsoft.WinGet.DSC/WinGetPackage";
    id = key;
    directives = {
      description = a.name or key;
      allowPrerelease = true;
    }
    // lib.optionalAttrs (!(a.user or false)) { securityContext = "elevated"; };
    settings = {
      inherit (a) id;
      source = a.source;
    }
    // lib.optionalAttrs (a ? version) { inherit (a) version; };
  };

  componentsUnit = key: a: {
    resource = "Microsoft.VisualStudio.DSC/VSComponents";
    id = "${key}-components";
    dependsOn = [ key ];
    directives = {
      description = "${a.name} workloads";
      allowPrerelease = true;
      securityContext = "elevated";
    };
    settings = a.vsComponents;
  };

  wingetApps = bySource "winget" // bySource "msstore";

  dsc = ''
    # yaml-language-server: $schema=https://aka.ms/configuration-dsc-schema/0.2
    # Generated from packages/windows-apps/apps.nix; edit that, not this file.
    # Apply: winget configure -f configuration.winget --accept-configuration-agreements
  ''
  + yaml {
    properties = {
      configurationVersion = "0.2.0";
      resources =
        lib.mapAttrsToList packageUnit wingetApps
        ++ lib.mapAttrsToList componentsUnit (lib.filterAttrs (_: a: a ? vsComponents) wingetApps);
    };
  };

  manifest = builtins.toJSON {
    apps = lib.attrValues normalized;
    remove = normalizedRemove;
    inherit ignore ignoreKeys scoopBuckets;
  };

  # What build.rs embeds (WINDOWS_APPS_DATA).
  data = runCommand "windows-apps-data" { } ''
    mkdir -p $out
    cp ${writeText "manifest.json" manifest} $out/manifest.json
    cp ${writeText "configuration.winget" dsc} $out/configuration.winget
  '';

  text = {
    inherit dsc manifest;
  };

  target = "x86_64-pc-windows-gnu";
  mingw = pkgs.pkgsCross.mingw-msvcrt-x86_64;
  linker = "${mingw.stdenv.cc}/bin/${mingw.stdenv.cc.targetPrefix}cc";
  rust = fenix.packages.${pkgs.stdenv.buildPlatform.system};
  # Host cargo/rustc/clippy plus the Windows standard library.
  toolchain = rust.combine [
    rust.stable.cargo
    rust.stable.rustc
    rust.stable.clippy
    rust.targets.${target}.stable.rust-std
  ];
  craneLib = (crane.mkLib pkgs).overrideToolchain toolchain;

  # Only Cargo.toml, Cargo.lock, build.rs and src/: editing apps.nix rebuilds
  # the crate (new data), never its dependencies.
  src = craneLib.cleanCargoSource ./.;
  cargoVendorDir = craneLib.vendorCargoDeps { inherit src; };

  # Rust std for windows-gnu links libpthread.a statically (-L below).
  # Panic locations carry source paths. Map the sandbox and the vendored crates
  # to neutral relative names, so the exe holds no build or store path (and
  # nothing of whoever built it); leakCheck below enforces that.
  remap = ''
    export CARGO_TARGET_X86_64_PC_WINDOWS_GNU_RUSTFLAGS="--remap-path-prefix=$NIX_BUILD_TOP=windows-apps --remap-path-prefix=${cargoVendorDir}=crates -L native=${mingw.windows.pthreads}/lib"
  '';

  crossArgs = {
    inherit src cargoVendorDir;
    pname = "windows-apps";
    strictDeps = true;
    doCheck = false;
    CARGO_BUILD_TARGET = target;
    CARGO_TARGET_X86_64_PC_WINDOWS_GNU_LINKER = linker;
    TARGET_CC = linker;
    depsBuildBuild = [ mingw.stdenv.cc ];
    preConfigure = remap;
  };
  crossDeps = craneLib.buildDepsOnly crossArgs;

  # Fails the build if an absolute Unix path survived: the sandbox, the store,
  # a home directory. allowedReferences = [ ] separately makes Nix refuse any
  # store path in the output.
  leakCheck = ''
    exe=$out/bin/windows-apps.exe
    test -f "$exe"
    grep -a -o -E '(/nix/store|/build/|/home/|/Users/|/tmp/|/root/|/var/)[[:alnum:]_./+-]*' "$exe" | sort -u > leaks || true
    if [ -s leaks ]; then
      echo "windows-apps.exe embeds build paths:" >&2
      cat leaks >&2
      exit 1
    fi
  '';

  tests = {
    # Unit tests on Linux, with the real list embedded (every pattern compiles,
    # every app has what its tier needs).
    unit = craneLib.cargoTest {
      inherit src cargoVendorDir;
      pname = "windows-apps";
      strictDeps = true;
      cargoArtifacts = craneLib.buildDepsOnly {
        inherit src cargoVendorDir;
        pname = "windows-apps";
        strictDeps = true;
      };
      WINDOWS_APPS_DATA = data;
    };
    # Clippy against the Windows target, where sys.rs is actually compiled.
    clippy = craneLib.cargoClippy (
      crossArgs
      // {
        cargoArtifacts = crossDeps;
        cargoClippyExtraArgs = "--all-targets -- --deny warnings";
        WINDOWS_APPS_DATA = data;
      }
    );
  };
in
craneLib.buildPackage (
  crossArgs
  // {
    cargoArtifacts = crossDeps;
    WINDOWS_APPS_DATA = data;
    # Stripped at link time (Cargo.toml); the native strip does not know PE.
    dontStrip = true;
    allowedReferences = [ ];
    postInstall = leakCheck;
    passthru = {
      inherit text data tests;
      apps = normalized;
    };
    meta = {
      description = "Install and drift-check the Windows apps declared in apps.nix";
      platforms = [ "x86_64-linux" ];
      mainProgram = "windows-apps";
    };
  }
)
