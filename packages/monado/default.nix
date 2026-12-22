# Monado (OpenXR runtime) from our fork: upstream main plus the commits on its
# `desu` branch; see docs/vr.md. To update, change rev and hash.
{
  monado,
  fetchFromGitHub,
}:
monado.overrideAttrs {
  version = "25.1.0-unstable-2026-12-22";
  src = fetchFromGitHub {
    owner = "blockgameentity";
    repo = "monado";
    rev = "bc487ee1365bab6c3550bc0032978a6906a6e2f3";
    hash = "sha256-JhhAeX7XmMUfs0Afh0oLzmfthWkBpXD+n274TcproWk=";
  };
  # nixpkgs' one patch is a backport from main.
  patches = [ ];
}
