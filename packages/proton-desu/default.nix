# proton-desu: GE-Proton for VRChat, with three changes:
#
# - ntdll.so with ntdll-spawn-no-fork.patch. Wine starts a process with two
#   fork()s, which copy the page tables of the whole game: VRChat froze for 0.3 s
#   at every video lookup. ntdll.so is prebuilt from the source of exactly this
#   release, see build-ntdll.sh. Another release needs a rebuild.
# - DXVK that compiles shaders without stopping the game, see dxvk-async.nix.
# - vr-only-for-vr-games.patch: starting Steam no longer turns on the headset.
#
# To update: change version, hashes and dxvkRev here, run build-ntdll.sh.
{
  fetchFromGitHub,
  fetchzip,
  pkgsCross,
  stdenvNoCC,
}:
let
  version = "GE-Proton11-20";
  ntdllFor = "GE-Proton11-20";

  # For GE's patches to DXVK. The commit is the release's dxvk submodule.
  geSource = fetchFromGitHub {
    owner = "GloriousEggroll";
    repo = "proton-ge-custom";
    rev = version;
    hash = "sha256-05hsE8QM4urhQnigTSJ6zC7+EEWoUc+BGKLHr3fNXJs=";
  };
  dxvk-async = pkgsCross.mingw-msvcrt-x86_64.callPackage ./dxvk-async.nix {
    inherit geSource;
    version = "3.2.1-11";
    rev = "104cf5c72298db77b12e86bb5159b1b6c077c1dc";
    hash = "sha256-ZdKncgoRU+qbeS8MTJeIDBo4FOkQMCAO8lLVqofl7RY=";
  };
in
assert ntdllFor == version;
stdenvNoCC.mkDerivation {
  pname = "proton-desu";
  inherit version;
  src = fetchzip {
    url = "https://github.com/GloriousEggroll/proton-ge-custom/releases/download/${version}/${version}-x86_64.tar.gz";
    hash = "sha256-uc5/ZGYB2IMo8oVQbzygurX/45JOjYEogs2dVX9Cq0c=";
  };

  outputs = [
    "out"
    "steamcompattool"
  ];
  patches = [ ./vr-only-for-vr-games.patch ];
  dontConfigure = true;
  dontBuild = true;
  # Runs in Steam's container: nothing in it may point to Nix's libraries.
  dontFixup = true;

  installPhase = ''
    runHook preInstall
    echo "Use this in programs.steam.extraCompatPackages." > $out
    cp -a . $steamcompattool
    chmod -R u+w $steamcompattool

    # Steam stores this name per game: the same for every version.
    substituteInPlace $steamcompattool/compatibilitytool.vdf \
      --replace-fail '"${version}-x86_64" // Internal' '"proton-desu" // Internal' \
      --replace-fail '"display_name" "${version}-x86_64"' '"display_name" "proton-desu"'

    install -m755 ${./ntdll.so} $steamcompattool/files/lib/wine/x86_64-unix/ntdll.so
    # Both or neither: d3d11.dll reads DXVK structures that dxgi.dll creates.
    for dll in d3d11 dxgi; do
      install -m755 ${dxvk-async}/bin/$dll.dll $steamcompattool/files/lib/wine/dxvk/x86_64-windows/$dll.dll
    done
    runHook postInstall
  '';

  passthru = { inherit dxvk-async; };
}
