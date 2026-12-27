# Monado (OpenXR runtime) from our fork: upstream main plus the commits on its
# `desu` branch; see docs/vr.md. To update, change rev and hash.
{
  monado,
  fetchFromGitHub,
}:
monado.overrideAttrs {
  version = "25.1.0-unstable-2026-12-27";
  src = fetchFromGitHub {
    owner = "blockgameentity";
    repo = "monado";
    rev = "55988bb268d73150590dc0fe933124a359d0cc02";
    hash = "sha256-moHTPMeuY6mizsJdHBZdUJ80P4lxhnuoGssFMWBvfX0=";
  };
  # nixpkgs' one patch is a backport from main.
  patches = [ ];
}
