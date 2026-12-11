# The Windows side of the desktop's dual boot, generated from apps.nix: a WinGet
# configuration for the winget/msstore tiers, apply-windows.ps1 (winget
# configure, Scoop, pinned installers, the manual list) and windows-drift.ps1
# (installed vs declared). See docs/windows.md.
#
# Plain text files only, so `nix eval --raw` on `.text.*` checks them without a
# build. The scripts carry the data and the configuration inline: each one runs
# on its own from wherever it is copied, a \\wsl.localhost share included.
{
  lib,
  writeText,
  linkFarm,
}:
let
  inherit (import ./apps.nix)
    apps
    remove
    ignore
    ignoreKeys
    scoopBuckets
    ;

  bySource = source: lib.filterAttrs (_: a: a.source == source) apps;

  # The fields every script needs, with defaults filled in.
  normalized = lib.mapAttrs (
    key: a:
    let
      name = a.name or key;
    in
    {
      inherit key name;
      inherit (a) source;
      id = a.id or null;
      detect = a.detect or [ "^${lib.escapeRegex name}" ];
      paths = a.paths or [ ];
      note = a.note or null;
    }
    // lib.optionalAttrs (a.source == "scoop") (
      let
        parts = lib.splitString "/" a.id;
      in
      {
        bucket = builtins.elemAt parts 0;
        # Scoop keeps apps under their lower-cased manifest name.
        scoopName = lib.toLower (builtins.elemAt parts 1);
      }
    )
    // lib.optionalAttrs (a.source == "direct") {
      inherit (a) url sha256;
      args = a.args or "";
      elevated = a.elevated or false;
    }
  ) apps;

  # The removal list in the same shape; registry (MSI) entries unless scoop.
  normalizedRemove = lib.mapAttrsToList (
    key: a:
    let
      name = a.name or key;
      source = a.source or "registry";
    in
    {
      inherit key name source;
      detect = a.detect or [ "^${lib.escapeRegex name}" ];
      paths = [ ];
      note = a.note or null;
    }
    // lib.optionalAttrs (source == "scoop") {
      scoopName = lib.toLower (lib.last (lib.splitString "/" a.id));
    }
  ) remove;

  # A small YAML emitter: block style, every string double-quoted through
  # toJSON (a JSON string is a valid YAML scalar). Enough for this file and far
  # easier to read than the JSON lib.generators.toYAML produces.
  yaml =
    let
      scalar =
        v:
        if builtins.isString v then
          builtins.toJSON v
        else if builtins.isBool v then
          lib.boolToString v
        else if v == null then
          "null"
        else if v == [ ] then
          "[]"
        else if v == { } then
          "{}"
        else
          toString v;
      nested = v: (builtins.isAttrs v && v != { }) || (builtins.isList v && v != [ ]);
      # Units read top-down like winget's own samples; other keys stay sorted.
      first = [
        "resource"
        "id"
        "dependsOn"
        "directives"
      ];
      keys = v: lib.filter (k: v ? ${k}) first ++ lib.subtractLists first (builtins.attrNames v);
      go =
        indent: v:
        if builtins.isList v then
          lib.concatMapStrings (
            x:
            if nested x then
              "${indent}- " + lib.removePrefix "${indent}  " (go "${indent}  " x)
            else
              "${indent}- ${scalar x}\n"
          ) v
        else
          lib.concatMapStrings (
            k:
            let
              x = v.${k};
            in
            if nested x then "${indent}${k}:\n${go "${indent}  " x}" else "${indent}${k}: ${scalar x}\n"
          ) (keys v);
    in
    go "";

  # One WinGetPackage unit per winget/msstore app. Machine-wide installers get
  # securityContext elevated, so a non-elevated `winget configure` asks for UAC
  # once for all of them and the per-user ones run as the user.
  packageUnit = key: a: {
    resource = "Microsoft.WinGet.DSC/WinGetPackage";
    id = key;
    directives = {
      description = a.name or key;
      allowPrerelease = true;
    }
    // lib.optionalAttrs (!(a.user or false)) { securityContext = "elevated"; };
    settings = {
      inherit (a) id;
      source = a.source;
    }
    // lib.optionalAttrs (a ? version) { inherit (a) version; };
  };

  componentsUnit = key: a: {
    resource = "Microsoft.VisualStudio.DSC/VSComponents";
    id = "${key}-components";
    dependsOn = [ key ];
    directives = {
      description = "${a.name} workloads";
      allowPrerelease = true;
      securityContext = "elevated";
    };
    settings = a.vsComponents;
  };

  wingetApps = bySource "winget" // bySource "msstore";

  dsc = ''
    # yaml-language-server: $schema=https://aka.ms/configuration-dsc-schema/0.2
    # Generated from packages/windows-apps/apps.nix; edit that, not this file.
    # Apply: winget configure -f configuration.winget --accept-configuration-agreements
  ''
  + yaml {
    properties = {
      configurationVersion = "0.2.0";
      resources =
        lib.mapAttrsToList packageUnit wingetApps
        ++ lib.mapAttrsToList componentsUnit (lib.filterAttrs (_: a: a ? vsComponents) wingetApps);
    };
  };

  manifest = builtins.toJSON {
    apps = lib.attrValues normalized;
    remove = normalizedRemove;
    inherit ignore ignoreKeys scoopBuckets;
  };

  # Single-quoted here-strings take everything verbatim up to a line starting
  # with '@; neither the JSON (one line) nor the YAML can produce one.
  script =
    name: body:
    assert !(lib.hasInfix "\n'@" dsc);
    ''
      # ${name}: generated from packages/windows-apps (apps.nix + ${body}).
      # Edit those and rebuild; this file is overwritten.
      $Manifest = @'
      ${manifest}
      '@ | ConvertFrom-Json
      $DscText = @'
      ${dsc}'@

    ''
    + builtins.readFile ./common.ps1
    + "\n"
    + builtins.readFile (./. + "/${body}");

  text = {
    dsc = dsc;
    apply = script "apply-windows.ps1" "apply.ps1";
    drift = script "windows-drift.ps1" "drift.ps1";
  };
in
linkFarm "windows-apps" [
  {
    name = "configuration.winget";
    path = writeText "configuration.winget" text.dsc;
  }
  {
    name = "apply-windows.ps1";
    path = writeText "apply-windows.ps1" text.apply;
  }
  {
    name = "windows-drift.ps1";
    path = writeText "windows-drift.ps1" text.drift;
  }
]
// {
  inherit text;
  apps = normalized;
}
