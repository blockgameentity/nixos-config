# Unity Editor for VRChat, packaged instead of installed through Unity Hub.
#
# VRChat pins one Unity version; changing it is a deliberate edit here (not done
# by the update bot). For a new version, look up its changeset and module URLs:
#   curl -s 'https://services.api.unity.com/unity/editor/release/v1/releases?version=<v>&platform=LINUX&architecture=X86_64' \
#     | jq '.results[0] | {shortRevision, url: .downloads[0].url, windows: [.downloads[0].modules[] | select(.id=="windows-mono") | .url]}'
# then replace `version`, `changeset` and both hashes (nix-prefetch-url <url>,
# then `nix hash convert --from nix32 --to sri`).
#
# home/desktop.nix installs it as a writable reflink copy in ~/Unity/Hub/Editor
# (Unity's package manager cannot work from read-only store files). The editor
# is a prebuilt binary for an ordinary Linux filesystem; it runs in
# Unity Hub's FHS environment (see home/desktop.nix), so nothing is patched.
# Unity Hub is still needed to sign in and hold the editor licence.
{
  lib,
  stdenvNoCC,
  fetchurl,
  p7zip,
  cpio,
}:
let
  version = "6000.0.67f1";
  changeset = "78a1c2bbeb6a";
  base = "https://download.unity3d.com/download_unity/${changeset}";

  editor = fetchurl {
    url = "${base}/LinuxEditorInstaller/Unity-${version}.tar.xz";
    hash = "sha256-OyIoXcjWvF+dvbZEA16fo3t1eoZ8c62PnYinmKkmwic=";
  };
  # Windows build support (Mono), needed to build and upload PC content. Unity
  # ships it for the Linux editor as a macOS installer package; its payload is
  # the contents of PlaybackEngines/WindowsStandaloneSupport, as Unity Hub
  # unpacks it.
  windowsMono = fetchurl {
    url = "${base}/MacEditorTargetInstaller/UnitySetup-Windows-Mono-Support-for-Editor-${version}.pkg";
    hash = "sha256-IxbUSjBqc0rMYCMv/p3kDLiDR/B9DX7cZedwOHHS4eQ=";
  };
in
stdenvNoCC.mkDerivation {
  pname = "unity-editor";
  inherit version;
  passthru = { inherit changeset; };

  nativeBuildInputs = [
    p7zip
    cpio
  ];
  dontUnpack = true;

  installPhase = ''
    runHook preInstall
    mkdir -p $out
    tar -xJf ${editor} -C $out
    windows=$out/Editor/Data/PlaybackEngines/WindowsStandaloneSupport
    mkdir -p "$windows" "$TMPDIR/windows-pkg"
    7z x -y -o"$TMPDIR/windows-pkg" ${windowsMono} > /dev/null
    (cd "$windows" && cpio -idm --quiet < "$TMPDIR/windows-pkg/Payload~")
    runHook postInstall
  '';

  # Prebuilt binaries that run inside an FHS environment: stripping or
  # patchelf would only risk breaking them.
  dontFixup = true;

  meta = {
    description = "Unity Editor ${version} with Windows (Mono) build support, for VRChat";
    homepage = "https://unity.com/releases/editor/whats-new/${lib.removeSuffix "f1" version}";
    license = lib.licenses.unfree;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = [ "x86_64-linux" ];
  };
}
