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
    rev = "af6e434135c36eb5e27feb8630006acff844e0d9";
    hash = "sha256-LgVqNTkatgsXqf2+RW4ED44e/wIBJto9tOGkWLLMDTA=";
  };
}
