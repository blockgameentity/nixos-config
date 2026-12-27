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
    rev = "adf9e8c707b164f6eed980cdd9bd68db47856b89";
    hash = "sha256-4tXwWfIWoZM16Yq2q04FPaH/r5H9Tm1PVfRJ4FLJmI8=";
  };
}
