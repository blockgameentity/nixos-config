# Blood (blood-lang.org) for Zed: highlighting, outline, brackets and indents.
# Zed's extension list does not have it, so this builds upstream's own extension
# (editors/zed in the Blood repo) into the folder Zed would unpack a download
# into; home/zed.nix links it into place. No language server: upstream's
# extension does not start one.
#
# To update: put the new Blood commit in `src`. If its extension.toml names
# another grammar commit the build stops and prints it; that one goes in
# `grammar`.
{
  lib,
  stdenvNoCC,
  fetchFromGitHub,
  lld,
  pkgsCross,
}:
let
  # The grammar with its generated parser.c, which the Blood repo leaves out.
  grammar = fetchFromGitHub {
    owner = "anomalyco";
    repo = "tree-sitter-blood";
    rev = "53868306130cb4039580b2d12bf9d57684f93ab8";
    hash = "sha256-5QUow1++wPsIuoDDuCIO/WQfLENPzgGqlgAFRE8BxIc=";
  };
  wasiCC = pkgsCross.wasi32.stdenv.cc;
in
stdenvNoCC.mkDerivation {
  pname = "zed-blood";
  version = "0.1.0";

  src = fetchFromGitHub {
    owner = "anomalyco";
    repo = "blood";
    rev = "72c73ae1f28dc18210b47c2e316e21fe5b054c78"; # after 0.0.19
    sparseCheckout = [ "editors/zed" ];
    hash = "sha256-iRxZrX0Zhd9E3IZKwXNANK7oUka3mDHVsW/2w2RimLM=";
  };
  sourceRoot = "source/editors/zed";

  nativeBuildInputs = [ lld ];

  # The compiler call Zed makes itself (crates/extension/src/extension_builder.rs),
  # without an entry point: the startup code of wasi-libc in nixpkgs imports
  # __wasi_init_tp, and Zed refuses a grammar with an import it does not know.
  buildPhase = ''
    runHook preBuild
    if ! grep -qF 'rev = "${grammar.rev}"' extension.toml; then
      echo "extension.toml wants another grammar commit than ${grammar.rev}:" >&2
      grep '^rev' extension.toml >&2
      exit 1
    fi
    mkdir grammars
    ${wasiCC}/bin/${wasiCC.targetPrefix}clang -fPIC -shared -Os -nostartfiles -Wl,--no-entry \
      -Wl,--export=tree_sitter_blood -Wl,--max-memory=4294967296 \
      -o grammars/blood.wasm \
      -I ${grammar}/src ${grammar}/src/parser.c ${grammar}/src/scanner.c
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    mkdir $out
    cp -r extension.toml grammars languages $out/
    runHook postInstall
  '';

  meta = {
    description = "Blood language support for the Zed editor";
    homepage = "https://github.com/anomalyco/blood";
    license = lib.licenses.mit;
    platforms = lib.platforms.unix;
  };
}
