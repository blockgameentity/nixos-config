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
    rev = "3bb078676d964f0cea7f3ebb085a96508b36cb1f";
    hash = "sha256-JcC5p35u2xt2iY/+CmdCUX5WnUg+Zp3ytPGe3Dc1jwY=";
  };
}
