# Valve Index through Monado instead of SteamVR's compositor; see docs/vr.md.
# Monado is socket activated: starting a VR game starts it.
{
  config,
  lib,
  pkgs,
  ...
}: let
  steamDir = "${config.users.users.${config.desu.primaryUser}.home}/.local/share/Steam";
  # OpenVR games (VRChat) load xrizer in place of SteamVR; it speaks OpenXR.
  openvrPaths = pkgs.writeText "openvrpaths.vrpath" (builtins.toJSON {
    version = 1;
    jsonid = "vrpathreg";
    external_drivers = null;
    config = [ "${steamDir}/config" ];
    log = [ "${steamDir}/logs" ];
    runtime = [ "${xrizer}/lib/xrizer" ];
  });
  xrizer = pkgs.callPackage ../packages/xrizer { };

  # The RTX 4090 has four display heads and the AW3425DW at 240 Hz seems to take
  # two, so with all three monitors on none is left for the headset: it stays dark
  # and Monado logs VK_ERROR_UNKNOWN. At 165 Hz, its next lower mode, all four fit.
  vr-displays = pkgs.writeShellApplication {
    name = "vr-displays";
    runtimeInputs = [ pkgs.wlr-randr pkgs.wlopm pkgs.jq pkgs.coreutils ];
    text = ''
      # vr-displays vr|desktop: ultrawide at 165 Hz for the headset, or back at 240.
      case "''${1:-}" in
        vr) mode=3440x1440@164.900Hz ;;
        desktop) mode=3440x1440@239.984Hz ;;
        *) echo "usage: vr-displays vr|desktop" >&2; exit 2 ;;
      esac
      outputs=$(timeout 5 wlr-randr --json)
      main=$(jq --raw-output 'first(.[] | select(.serial == "531H274" and .enabled) | .name) // empty' <<<"$outputs")
      [ -n "$main" ] || exit 0
      # Blanked by idle.sh: on now, because later it would freeze the headset.
      if [ "$1" = vr ]; then timeout 5 wlopm --on "$main" || true; fi
      # Two monitors and the headset fit at 240 Hz.
      if [ "$1" = vr ] && [ "$(jq '[.[] | select(.enabled)] | length' <<<"$outputs")" -lt 3 ]; then exit 0; fi
      # The driver may need a moment to give up the headset's head.
      for _ in 1 2 3 4 5; do
        if timeout 5 wlr-randr --output "$main" --mode "$mode"; then exit 0; fi
        sleep 1
      done
      exit 1
    '';
  };
in {
  services.monado = {
    enable = true;
    package = pkgs.callPackage ../packages/monado { };
    defaultRuntime = true;
    # SteamVR leaves its own ~/.config/openxr/1/active_runtime.json, which wins
    # over the system default.
    forceDefaultRuntime = true;
  };

  # With any VRR-capable monitor connected (the AW3425DW), even with VRR off, the
  # NVIDIA driver shows headset frames at once instead of at the vblank: a
  # horizontal tear line at a fixed height. Hiding VRR support restores vsync. It
  # also means no VRR on the monitors. See docs/vr.md.
  boot.kernelParams = [ "nvidia-modeset.conceal_vrr_caps=1" ];

  systemd.user.services.monado = {
    preStart = ''
      ${lib.getExe vr-displays} vr || echo "vr-displays: could not free a display head"
      # SteamVR rewrites this file whenever it runs.
      mkdir --parents "$HOME/.config/openvr"
      ln --symbolic --force ${openvrPaths} "$HOME/.config/openvr/openvrpaths.vrpath"
    '';
    environment = {
      # Tracking by Valve's own lighthouse driver, from the SteamVR install.
      STEAMVR_LH_ENABLE = "1";
      # Our fork: known controllers and trackers may be off at start.
      LH_REMEMBER_DEVICES = "1";
      # DRM lease from Wayfire: the headset is ours alone, with its vblank events.
      XRT_COMPOSITOR_FORCE_WAYLAND_DIRECT = "1";
      # 90 Hz (mode 0). Monado would take 144, which VRChat cannot hold and which
      # runs the headset hotter.
      XRT_COMPOSITOR_DESIRED_MODE = "0";
      # Render resolution per axis (default 140): three times the pixels. VRChat is limited
      # by the CPU, so the RTX 4090 has room for it.
      XRT_COMPOSITOR_SCALE_PERCENTAGE = "240";
      # Floor for our fork's adaptive compositor time (adapt_comp_time). With
      # gpuMinClock active, compositing finishes in ~0.3 ms GPU / ~1.4 ms total;
      # a 5 ms floor pinned it at 5.00 ms and wasted ~3 ms of latency and app
      # headroom every frame. adapt_comp_time grows immediately up to half a
      # frame if anything ever runs late.
      U_PACING_COMP_MIN_TIME_MS = "1.5";
      # Activates our fork's anti-half-rate app pacer (commit 92b649ac): frames
      # slightly over 11.1 ms keep their slot instead of dropping to 45 fps.
      U_PACING_APP_USE_MIN_FRAME_PERIOD = "1";
      # Lists the headset's modes in the journal, for XRT_COMPOSITOR_DESIRED_MODE.
      XRT_COMPOSITOR_PRINT_MODES = "1";
      XRT_COMPOSITOR_LOG = "info";
      # Logs which pacer runs.
      U_PACING_COMPOSITOR_LOG = "info";
      # Headset off and base stations to standby once the last game has been gone
      # for this long; overlays don't count (our fork).
      IPC_EXIT_WHEN_IDLE = "1";
      IPC_EXIT_WHEN_IDLE_DELAY_MS = "30000";
      # Frame timing of the session, about 83 MB per hour. In RAM (/run/user), so
      # that a busy disk never holds up a frame; at the limit it starts over and
      # keeps the full file as .old. postStop moves it to disk.
      XRT_METRICS_FILE = "%t/monado-metrics.pb";
      XRT_METRICS_MAX_MB = "128";
    };
    # Keeps the last session; skips starts without a game (under 1 MB).
    postStop = ''
      ${lib.getExe vr-displays} desktop || echo "vr-displays: could not go back to 240 Hz"
      new="$XDG_RUNTIME_DIR/monado-metrics.pb"
      dir="$HOME/.local/state/monado"
      if [ -e "$new.old" ] || [ "$(stat --format=%s "$new" 2>/dev/null || echo 0)" -gt 1000000 ]; then
        mkdir --parents "$dir"
        rm --force "$dir/last-session.pb.old"
        mv --force "$new" "$dir/last-session.pb"
        if [ -e "$new.old" ]; then mv "$new.old" "$dir/last-session.pb.old"; fi
      fi
    '';
  };

  # Both follow Monado: bindsTo (not partOf) also stops them when Monado exits
  # by itself after the idle delay.

  # SteamVR normally wakes the base stations over Bluetooth; Monado does not.
  # Its own unit, so a slow scan never delays the headset.
  systemd.user.services.vr-base-stations = {
    description = "Lighthouse base stations: on with Monado, standby after it";
    wantedBy = [ "monado.service" ];
    bindsTo = [ "monado.service" ];
    after = [ "monado.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "-${lib.getExe pkgs.lighthouse-steamvr} --state on";
      ExecStop = "-${lib.getExe pkgs.lighthouse-steamvr} --state standby";
      TimeoutStopSec = 60;
    };
  };

  # Overlay: desktop windows, watch and keyboard inside VR.
  systemd.user.services.wayvr = {
    description = "WayVR overlay";
    wantedBy = [ "monado.service" ];
    bindsTo = [ "monado.service" ];
    after = [ "monado.service" ];
    serviceConfig = {
      ExecStart = "${lib.getExe pkgs.wayvr} --openxr --wait --replace";
      Restart = "on-failure";
      RestartSec = 3;
    };
  };

  programs.steam.package = pkgs.steam.override {
    extraProfile = ''
      # Make Monado visible inside Steam's container.
      export PRESSURE_VESSEL_IMPORT_OPENXR_1_RUNTIMES=1
      # Proton cannot resolve NixOS' TZ and falls back to UTC.
      unset TZ
      # Keep the VR hardware out of Wine's HID bus: with Monado running the dongles,
      # radio and headset stream thousands of reports/s, which cost winedevice and
      # wineserver most of a core. Games reach VR through OpenVR, not HID.
      export PROTON_DISABLE_HIDRAW=0x28DE/0x2101,0x28DE/0x2102,0x28DE/0x2300
      # VRChat worlds and avatars quickly evict NVIDIA's default 1 GB shader cache.
      export __GL_SHADER_DISK_CACHE_SIZE=4294967296
      export __GL_SHADER_DISK_CACHE_SKIP_CLEANUP=1
    '';
  };

  environment.systemPackages = [
    pkgs.wayvr # wayvrctl, and to start it by hand
    vr-displays
    pkgs.lighthouse-steamvr
  ];

  # Keep Valve's Index internal USB hubs (28de:2613, 0424:2744) and Watchman
  # dongles awake so waking trackers or polling USB never stalls on autosuspend.
  services.udev.extraRules = ''
    ACTION=="add|change", SUBSYSTEM=="usb", ATTR{idVendor}=="28de", TEST=="power/control", ATTR{power/control}="on"
    ACTION=="add|change", SUBSYSTEM=="usb", ATTR{idVendor}=="0424", ATTR{idProduct}=="2744", TEST=="power/control", ATTR{power/control}="on"
  '';

  # Also set at boot: a game reads these before it connects, so while they name
  # SteamVR it never reaches Monado's socket, and the links Monado makes at its
  # own start come too late.
  home-manager.users.${config.desu.primaryUser}.xdg.configFile = {
    "openvr/openvrpaths.vrpath" = {
      source = openvrPaths;
      force = true;
    };
    "openxr/1/active_runtime.json" = {
      source = "${config.services.monado.package}/share/openxr/1/openxr_monado.json";
      force = true;
    };
  };
}
