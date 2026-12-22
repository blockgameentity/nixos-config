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
    rev = "4f04a71dcb97ca895378a7a5184c26af8983f2b5";
    hash = "sha256-TqYfRStzS+Ms0GVAV01EV/SAsVjjbhqaWfUASzkUSu8=";
  };
  # nixpkgs' one patch is a backport from main.
  patches = [ ];
}
