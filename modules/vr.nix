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
  wayvr = pkgs.callPackage ../packages/wayvr { };
  # What VRChat's threads do during a session, to see what limits it.
  vr-threads = pkgs.writeShellScriptBin "vr-threads" ''
    exec ${pkgs.python3}/bin/python3 -I ${../packages/vr-threads/vr-threads.py} "$@"
  '';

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

  # The Index microphone sends pure silence until the headset's DisplayPort audio
  # has run, so feed that silence for as long as VR runs. PipeWire is bypassed: its
  # profile for the graphics card has one output, and that is a monitor's.
  vr-mic = pkgs.writeShellApplication {
    name = "vr-mic";
    runtimeInputs = [ pkgs.pipewire pkgs.alsa-utils pkgs.jq pkgs.gnugrep pkgs.gnused pkgs.coreutils ];
    text = ''
      # vr-mic vr|desktop: feed the headset and use its microphone, or go back to
      # the microphone from before.
      saved="''${XDG_STATE_HOME:-$HOME/.local/state}/vr-mic-previous"
      key=default.configured.audio.source
      index=alsa_input.usb-Valve_Corporation_Valve_VR_Radio

      get_default() {
        timeout 5 pw-metadata 0 "$key" | sed --quiet "s/.*key:'$key' value:'\(.*\)' type:.*/\1/p"
      }
      set_default() {
        if [ -n "$1" ]; then
          timeout 5 pw-metadata 0 "$key" "$1" Spa:String:JSON >/dev/null
        else
          timeout 5 pw-metadata --delete 0 "$key" >/dev/null
        fi
      }

      use_index_mic() {
        local mic previous
        mic=$(timeout 5 pw-dump | jq --raw-output --arg index "$index" \
          'first(.[].info?.props? | select(."media.class"? == "Audio/Source") | ."node.name" | select(startswith($index))) // empty') || return 1
        [ -n "$mic" ] || return 1
        previous=$(get_default) || return 1
        # Already the Index after a crash: what was saved then is still right.
        if [[ "$previous" != *"$index"* ]]; then
          mkdir --parents "$(dirname "$saved")"
          printf '%s' "$previous" >"$saved"
        fi
        set_default "$(jq --null-input --compact-output --arg name "$mic" '{name: $name}')" || return 1
        echo "microphone: $mic"
      }

      # ALSA device of the headset, by the monitor name in its ELD ("Index HMD").
      # The number changes with the connected monitors.
      headset_output() {
        local eld card device
        eld=$(grep --files-with-matches --no-messages 'monitor_name.*Index HMD' /proc/asound/card*/eld* | head --lines=1) || return 0
        card=''${eld#/proc/asound/card}
        card=''${card%%/*}
        for device in $(amixer --card "$card" controls | sed --quiet "s/.*name='ELD',device=\([0-9]*\).*/\1/p"); do
          if amixer --card "$card" cget "iface=PCM,name=ELD,device=$device" | grep --quiet '0x49,0x6e,0x64,0x65,0x78,0x20,0x48,0x4d,0x44'; then
            echo "hw:$card,$device"
            return 0
          fi
        done
      }

      case "''${1:-}" in
        vr) ;;
        desktop)
          [ -e "$saved" ] || exit 0
          # Leave a microphone picked by hand during VR alone.
          current=$(get_default)
          if [[ "$current" == *"$index"* ]]; then set_default "$(cat "$saved")"; fi
          rm "$saved"
          exit 0
          ;;
        *) echo "usage: vr-mic vr|desktop" >&2; exit 2 ;;
      esac

      switched=
      player=
      playing=
      trap '[ -z "$player" ] || kill "$player" 2>/dev/null || true' EXIT
      trap 'exit 0' TERM INT
      while true; do
        if [ -z "$switched" ] && use_index_mic; then switched=1; fi
        output=$(headset_output) || output=
        if [ -n "$player" ] && { [ "$output" != "$playing" ] || ! kill -0 "$player" 2>/dev/null; }; then
          kill "$player" 2>/dev/null || true
          wait "$player" || true
          player=
        fi
        if [ -z "$player" ] && [ -n "$output" ]; then
          aplay --quiet --device="$output" --file-type=raw --format=S16_LE --rate=48000 --channels=2 \
            --buffer-time=500000 /dev/zero &
          player=$!
          playing=$output
          echo "feeding silence to $output"
        fi
        # In the background, so that SIGTERM is handled at once.
        sleep 5 &
        wait $! || true
      done
    '';
  };

  # VRChat ignores Unity's -screen-width/-screen-height flags and forces a
  # fullscreen 2D desktop mirror, costing Wayfire ~47% of a P-core. Minimizing
  # the window via Wayfire IPC drops Wayfire to ~15% without stalling Wine's
  # Wayland frame loop (measured +3 fps, -0.48 ms p95 CPU) and leaves desktop
  # VRChat untouched because this service only runs alongside monado.service.
  vrMinimizeMirror = pkgs.writeText "vr-minimize-mirror.py" ''
    import glob
    import json
    import os
    import signal
    import socket
    import struct
    import sys
    import time

    MATCH_APP_IDS = {"vrchat.exe", "steam_app_438100"}
    IGNORE_APP_IDS = {"start_protected_game.exe"}
    MATCH_TITLES = {"VRChat"}
    STARTUP_GRACE_SEC = 20.0


    def find_socket():
        sock = os.environ.get("WAYFIRE_SOCKET")
        if sock and os.path.exists(sock):
            return sock
        runtime = os.environ.get("XDG_RUNTIME_DIR", "")
        matches = sorted(glob.glob(os.path.join(runtime, "wayfire-*.socket")))
        return matches[0] if matches else None


    def recv_exact(conn, n):
        buf = bytearray()
        while len(buf) < n:
            chunk = conn.recv(n - len(buf))
            if not chunk:
                return None
            buf.extend(chunk)
        return bytes(buf)


    def recv_msg(conn):
        hdr = recv_exact(conn, 4)
        if hdr is None:
            return None
        length = struct.unpack("<I", hdr)[0]
        payload = recv_exact(conn, length)
        if payload is None:
            return None
        return json.loads(payload)


    def send_msg(conn, method, data=None):
        payload = json.dumps({"method": method, "data": data or {}}).encode()
        conn.sendall(struct.pack("<I", len(payload)) + payload)


    def wf_call(sock_path, method, data=None):
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as conn:
            conn.settimeout(5.0)
            conn.connect(sock_path)
            send_msg(conn, method, data)
            return recv_msg(conn)


    def is_vr_mirror(view):
        if not isinstance(view, dict):
            return False
        if view.get("role") != "toplevel":
            return False
        app_id = (view.get("app-id") or "").lower()
        if app_id in IGNORE_APP_IDS:
            return False
        title = view.get("title") or ""
        return app_id in MATCH_APP_IDS or title in MATCH_TITLES


    def minimize_view(sock_path, view, first_seen):
        if not is_vr_mirror(view):
            return
        vid = view.get("id")
        if vid is None:
            return
        now = time.monotonic()
        if vid in first_seen and (now - first_seen[vid]) > STARTUP_GRACE_SEC:
            return
        first_seen.setdefault(vid, now)
        if view.get("minimized") and not view.get("fullscreen"):
            return
        try:
            if view.get("fullscreen"):
                wf_call(sock_path, "wm-actions/set-fullscreen", {"id": vid, "state": False})
            wf_call(sock_path, "wm-actions/set-minimized", {"id": vid, "state": True})
            print(
                f"vr-minimize-mirror: minimized view {vid} ({view.get('app-id')!r})",
                flush=True,
            )
        except OSError as exc:
            print(f"vr-minimize-mirror: ipc error: {exc}", file=sys.stderr, flush=True)


    def main():
        signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
        signal.signal(signal.SIGINT, lambda *_: sys.exit(0))
        first_seen = {}

        while True:
            sock_path = find_socket()
            if not sock_path:
                time.sleep(2.0)
                continue
            try:
                views = wf_call(sock_path, "window-rules/list-views")
                if isinstance(views, list):
                    for view in views:
                        minimize_view(sock_path, view, first_seen)

                with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as watch:
                    watch.connect(sock_path)
                    send_msg(
                        watch,
                        "window-rules/events/watch",
                        {
                            "events": [
                                "view-mapped",
                                "view-app-id-changed",
                                "view-title-changed",
                                "view-fullscreen",
                            ]
                        },
                    )
                    if recv_msg(watch) is None:
                        continue
                    while True:
                        ev = recv_msg(watch)
                        if ev is None:
                            break
                        minimize_view(sock_path, ev.get("view"), first_seen)
            except OSError as exc:
                print(f"vr-minimize-mirror: reconnect after {exc}", file=sys.stderr, flush=True)
                time.sleep(1.0)


    if __name__ == "__main__":
        main()
  '';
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
      # So no camera tracking: leaves out basalt, which the module adds by default
      # and which does not build with lz4 1.11.
      VIT_SYSTEM_LIBRARY_PATH = null;
      # Our fork: known controllers and trackers may be off at start.
      LH_REMEMBER_DEVICES = "1";
      # Controllers and trackers switch themselves off when Monado stops. Nothing can
      # switch them on again from here: their radio is off too.
      LH_STANDBY_ON_EXIT = "1";
      # DRM lease from Wayfire: the headset is ours alone, with its vblank events.
      XRT_COMPOSITOR_FORCE_WAYLAND_DIRECT = "1";
      # 90 Hz (mode 0). Monado would take 144, which VRChat cannot hold and which
      # runs the headset hotter.
      XRT_COMPOSITOR_DESIRED_MODE = "0";
      # Render resolution per axis (default 140): twice the pixels. At 240 the RTX 4090
      # alone took over 11 ms for up to half the frames in busy worlds.
      XRT_COMPOSITOR_SCALE_PERCENTAGE = "200";
      # Floor for our fork's adaptive compositor time (adapt_comp_time). With
      # gpuMinClock active, compositing finishes in ~0.3 ms GPU / ~1.4 ms total;
      # a 5 ms floor pinned it at 5.00 ms and wasted ~3 ms of latency and app
      # headroom every frame. adapt_comp_time grows immediately up to 70% of a
      # frame if anything ever runs late. Also lower the percentage floor from
      # its 20% (2.22 ms) default so 1.5 ms actually takes effect at 90 Hz.
      U_PACING_COMP_MIN_TIME_MS = "1.5";
      U_PACING_COMP_TIME_FRACTION_PERCENT = "13.5";
      # Activates our fork's anti-half-rate app pacer (commit 92b649ac): frames
      # slightly over 11.1 ms keep their slot instead of dropping to 45 fps.
      U_PACING_APP_USE_MIN_FRAME_PERIOD = "1";
      # Our fork: moves things along in refreshes for which the game was
      # late, with the GPU's optical flow unit. No added latency; outlines of
      # moving objects may smear. "0" turns it off.
      XRT_COMPOSITOR_MOTION_SMOOTHING = "1";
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
      # keeps the full file as .old, so this holds 6 hours, and never less than
      # the last 6 of a longer session. postStop moves it to disk.
      XRT_METRICS_FILE = "%t/monado-metrics.pb";
      XRT_METRICS_MAX_MB = "512";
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

  # Index microphone in VR, the previous one afterwards.
  systemd.user.services.vr-mic = {
    description = "Valve Index microphone while Monado runs";
    wantedBy = [ "monado.service" ];
    bindsTo = [ "monado.service" ];
    after = [ "monado.service" "pipewire.service" "wireplumber.service" ];
    serviceConfig = {
      ExecStart = "${lib.getExe vr-mic} vr";
      ExecStopPost = "${lib.getExe vr-mic} desktop";
      Restart = "on-failure";
      RestartSec = 3;
      TimeoutStopSec = 15;
    };
  };

  # Overlay: desktop windows, watch and keyboard inside VR.
  systemd.user.services.wayvr = {
    description = "WayVR overlay";
    wantedBy = [ "monado.service" ];
    bindsTo = [ "monado.service" ];
    after = [ "monado.service" ];
    serviceConfig = {
      ExecStart = "${lib.getExe wayvr} --openxr --wait --replace";
      Restart = "on-failure";
      RestartSec = 3;
      # WayVR does not exit cleanly on SIGTERM while Monado tears down; cap
      # stop wait so monado.service does not stall for systemd's 90 s default.
      TimeoutStopSec = 5;
    };
  };

  # Reads the counters of /proc 20 times a second and the GPU load every 5 s,
  # 0.5 % of a core, on the E-cores.
  systemd.user.services.vr-threads = {
    description = "Record what VRChat's threads do while Monado runs";
    wantedBy = [ "monado.service" ];
    bindsTo = [ "monado.service" ];
    after = [ "monado.service" ];
    serviceConfig = {
      ExecStart = "${lib.getExe vr-threads} record %S/monado";
      # Ends with the game; the next game in the same session gets its own file.
      Restart = "always";
      RestartSec = 5;
      Nice = 19;
    } // lib.optionalAttrs (config.desu.vrPerformance.buildCpus != null) {
      CPUAffinity = config.desu.vrPerformance.buildCpus;
    };
  };

  # Auto-minimize VRChat's 2D desktop mirror once when mapped during VR.
  systemd.user.services.vr-minimize-mirror = {
    description = "Minimize VRChat 2D mirror window while Monado runs";
    wantedBy = [ "monado.service" ];
    bindsTo = [ "monado.service" ];
    after = [ "monado.service" ];
    serviceConfig = {
      ExecStart = "${pkgs.python3}/bin/python3 ${vrMinimizeMirror}";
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
      # Expose only the 6 dedicated physical game P-cores of the i7-14700K to
      # Wine/Proton (no E-cores, no SMT sibling contention, and completely off
      # physical P-cores 6-7 where Monado RT threads + nvidia/xhci_hcd IRQs run).
      # Matches vr-performance.nix gameCpus ("0-11") so Unity spawns 5 Job.Worker
      # threads with zero oversubscription; overridable per game in Launch Options.
      export WINE_CPU_TOPOLOGY="''${WINE_CPU_TOPOLOGY:-6:0,2,4,6,8,10}"
      # Of those six cores, four may compile shaders. VRChat keeps drawing meanwhile
      # (packages/proton-desu/dxvk-async.nix) and needs the other two: with six its
      # frames got longer, and with two, avatars took up to 9 s. See "Avatar freezes" in docs/vr.md.
      # One frame in the queue keeps the input delay low when playing on the desktop.
      export DXVK_CONFIG="''${DXVK_CONFIG:-dxvk.numCompilerThreads = 4; dxvk.maxFrameLatency = 1}"
    '';
  };

  environment.systemPackages = [
    wayvr # wayvrctl, and to start it by hand
    vr-threads # vr-threads report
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
