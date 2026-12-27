# xrizer (OpenVR games to OpenXR) from our fork: upstream main plus the commits on its
# `desu` branch; see docs/vr.md. To update, change rev and hash.
{
  xrizer,
  fetchFromGitHub,
}:
xrizer.overrideAttrs {
  src = fetchFromGitHub {
    owner = "blockgameentity";
    repo = "xrizer";
    rev = "37f0e097c3dd8879070c83b3de6ce13cc00e79e1";
    hash = "sha256-bmMR2bizUPUDu5PiIpgSibHTlsbgVDtjKmbwXwyvomU=";
  };
}
