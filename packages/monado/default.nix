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
    rev = "7b85eb93f79b26fe092ca7b23b4ecd78f06f8a17";
    hash = "sha256-9tFCYMgWhTzu2eLc9wH64BLLLKKLRTU6RHE6DVgJqP4=";
  };
  # nixpkgs' one patch is a backport from main.
  patches = [ ];
}
