# Fills `@name@` placeholders in the config files kept verbatim under home/files/
# (wayfire.ini, starship.toml, slideshow.sh) with the matching color from
# palette.nix, without its `#`, so each file keeps its own color syntax:
# `\#@accent@FF` in wayfire.ini, `#@accent@` in TOML. Syntax colors are reached
# as `@tokens.keyword@`. An unknown or misspelt placeholder fails evaluation
# instead of shipping an invalid color.
let
  p = import ./palette.nix;
  top = builtins.filter (n: builtins.isString p.${n}) (builtins.attrNames p);
  colors =
    map (n: { name = n; value = p.${n}; }) top
    ++ map (n: { name = "tokens.${n}"; value = p.tokens.${n}; }) (builtins.attrNames p.tokens);
in
text:
let
  filled = builtins.replaceStrings (map (c: "@${c.name}@") colors) (
    map (c: builtins.substring 1 6 c.value) colors
  ) text;
  # Only lowerCamel words count, so wpctl's @DEFAULT_AUDIO_SINK@ passes through.
  left = builtins.filter builtins.isList (builtins.split "@([a-z][A-Za-z.]*)@" filled);
in
if left == [ ] then
  filled
else
  throw "palette-fill: no palette color named ${toString (map builtins.head left)}"
