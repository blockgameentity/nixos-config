# Monado (OpenXR runtime) from our fork: upstream main plus the commits on its
# `desu` branch; see docs/vr.md. To update, change rev and hash.
{
  monado,
  fetchFromGitHub,
}:
monado.overrideAttrs {
  version = "25.1.0-unstable-2026-12-25";
  src = fetchFromGitHub {
    owner = "blockgameentity";
    repo = "monado";
    rev = "790cb70179049af255567cc7e53b15a35750e192";
    hash = "sha256-3DmnVFxF2oZTHnOmsl+taCV0bBjQnJcrS1Aza4+MqOs=";
  };
  # nixpkgs' one patch is a backport from main.
  patches = [ ];
}
