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
    rev = "251dbff817fc6b33836c4cf802b89b8fbae3dd21";
    hash = "sha256-3KKZrdiPY/LSo2t5bvhORBkXlxNEtBiozSuyTTyiysw=";
  };
  # nixpkgs' one patch is a backport from main.
  patches = [ ];
}
