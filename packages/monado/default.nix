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
    rev = "fb67fb1d7aef8854f8983f24d6074f0203d7e07b";
    hash = "sha256-wzFu4o0g0ZzeQbjdxNPbeccPEut+z5O+hVhSe0yWLfo=";
  };
  # nixpkgs' one patch is a backport from main.
  patches = [ ];
}
