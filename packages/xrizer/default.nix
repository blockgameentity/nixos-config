# xrizer (OpenVR games to OpenXR) from our fork: 0.6 plus the commits on its
# `desu` branch; see docs/vr.md. To update, change rev and hash.
{
  xrizer,
  fetchFromGitHub,
}:
xrizer.overrideAttrs {
  src = fetchFromGitHub {
    owner = "blockgameentity";
    repo = "xrizer";
    rev = "d0d6dfd99657a77396859ba3cbf284caee71c8db";
    hash = "sha256-9OR2S/Gg9/3E8V4W9MUQvOKhTy4Yd4NVsZLgx8TGbfk=";
  };
}
