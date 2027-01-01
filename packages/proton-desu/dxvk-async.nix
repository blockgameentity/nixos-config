# DXVK's d3d11.dll and dxgi.dll for VRChat: the source GE-Proton has,
# plus dxvk-gplasync (https://gitlab.com/Ph42oN/dxvk-gplasync), ported to it.
# A draw whose shaders are not ready yet is skipped instead of waited for, so a new
# avatar appears piece by piece and the game goes on. Only for render targets that
# have been in use for more than 5 frames; anything else still waits. Off: DXVK_ASYNC=0.
#
# What differs from gplasync, measured with 40 new shaders in one frame (500 ms plain):
# - It counted presented frames to tell a steady target. A minimized desktop window,
#   which VRChat has in VR, presents none, so nothing was ever skipped.
# - It still waited for the conversion from D3D11 bytecode: 210 ms.
# - It queued a pipeline again at every skipped draw, and the copies blocked the
#   compiler threads: shaders showed up after 1.5 s. Now after 0.5 s, like plain DXVK,
#   with no frame over 6 ms.
{
  lib,
  dxvk_2,
  fetchFromGitHub,
  pkgsBuildHost,
  geSource,
  version,
  rev,
  hash,
}:
dxvk_2.overrideAttrs (old: {
  pname = "dxvk-async";
  inherit version;
  src = fetchFromGitHub {
    owner = "doitsujin";
    repo = "dxvk";
    inherit rev hash;
    fetchSubmodules = true;
  };
  patches = old.patches or [ ];
  # Replaces nixpkgs' edits, which are for 2.7.1; of those only the last is needed.
  postPatch = ''
    # GE's own, in the order its build script has them.
    grep -oE 'patches/dxvk/[a-z0-9-]+\.patch' ${geSource}/patches/protonprep-valve-staging.sh |
      while read -r p; do echo "$p"; patch -Np1 < "${geSource}/$p"; done
    patch -Np1 < ${./dxvk-async.patch}
    substituteInPlace subprojects/libdisplay-info/tool/gen-search-table.py \
      --replace-fail "/usr/bin/env python3" "${lib.getBin pkgsBuildHost.python3}/bin/python3"
  '';
  # Names of monitor makers, which would need a Windows build of hwdata.
  mesonFlags = (old.mesonFlags or [ ]) ++ [ "-Dlibdisplay-info:pnp-ids=disabled" ];
  doCheck = false;
})
