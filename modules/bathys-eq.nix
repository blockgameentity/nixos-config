# EQ for the Focal Bathys, which reach the desktop through the Avantree DG60P
# Bluetooth transmitter (a USB audio device; its USB descriptor calls it
# "Mpow HC5"). Two PipeWire filter-chain sinks:
#
#   everything ──────────────► "Headphones (Bathys EQ)" ─► DG60P
#   limusic ─► "Bathys music tilt" ─┘   (correction)
#              (V-shape)
#
#  1. "Headphones (Bathys EQ)": correction to the Harman over-ear target, from
#     oratory1990's measurement via AutoEq (results/oratory1990/over-ear/
#     Focal Bathys, all 10 filters, AutoEq's -4 dB preamp; largest boost
#     +3.8 dB). RTINGS' (B&K 5128) and Super Review's wireless measurements
#     agree on the main faults it fixes: a dip at ~800 Hz and recessed 2.2 and
#     4.2 kHz. This is the sink to pick in the volume popup.
#  2. "Bathys music tilt": a V-shape for limusic only, by request ("punchy"):
#     +4.5 dB low shelf at 150 Hz, +2.5 dB high shelf at 6 kHz, -0.5 dB
#     preamp. It plays into sink 1. Through both, the largest boost is
#     +4.1 dB against -4.5 dB of preamp, so nothing clips (filter-chain links
#     are float, so the boost between the two stages does not clip either).
#
# Resilience against USB disconnects / re-enumeration / `.2` node-name suffixes:
#  - Both filter-chains set `node.linger = true` + `node.dont-fallback = true`
#    + `node.dont-reconnect = false`. Without `node.linger = true`, WirePlumber's
#    `find-defined-target` calls `node:request_destroy()` whenever the target is
#    absent (e.g. at boot or during a USB reset), permanently unloading both
#    filter-chain modules until PipeWire restarts.
#  - `effect_output.bathys_eq` does NOT hardcode a fragile ALSA `node.name`
#    (which drifts to `.analog-stereo.2`, `-01`, etc. across USB reconnects).
#    Instead, the WirePlumber `linking/bathys-target` hook resolves the live
#    DG60P sink dynamically by USB VID:PID (`USB0a12:4007`), ALSA card/id
#    (`DG60P` / `Avantree DG60P`), or `node.name` pattern on every rescan.
#  - An ALSA monitor rule tags the DG60P sink and lowers its session priority
#    below `Headphones (Bathys EQ)` so a USB reconnect does not steal default
#    output away to the raw un-EQ'd dongle.
#
# Try changes live before writing them down, e.g.
#   pw-cli s <id of effect_input.bathys_music> Props '{ params = [ "bass:Gain" 6.0 ] }'
# (filter-chain runs these mono graphs once per channel and applies a control
# to both copies). Keep each path's preamp at least as low as its largest boost.
{ ... }: let
  bq = name: label: freq: q: gain: {
    type = "builtin";
    inherit name label;
    control = { Freq = freq; Q = q; Gain = gain; };
  };
  preamp = mult: {
    type = "builtin";
    name = "preamp";
    label = "linear";
    control = { Mult = mult; Add = 0.0; };
  };

  # A stereo sink running `nodes` in series.
  # When `target` is null, WirePlumber's `linking/bathys-target` hook resolves
  # the live hardware sink dynamically so USB renames never break the chain.
  sink = { id, description, nodes, target ? null, prioritySession ? 1200, extraPlaybackProps ? { } }: let
    names = map (n: n.name) nodes;
    basePlaybackProps = {
      "node.name" = "effect_output.${id}";
      "node.passive" = true;
      # Stay alive across USB disconnects / boot races instead of letting
      # WirePlumber destroy the stream and unload the filter-chain module.
      "node.linger" = true;
      # With the target gone, stay silent rather than falling back to the
      # default sink (the speakers).
      "node.dont-fallback" = true;
      "node.dont-reconnect" = false;
      "stream.dont-remix" = true;
    } // (if target != null then { "target.object" = target; } else { })
      // extraPlaybackProps;
  in {
    name = "libpipewire-module-filter-chain";
    args = {
      "node.description" = description;
      "media.name" = description;
      "filter.graph" = {
        inherit nodes;
        links = builtins.genList (i: {
          output = "${builtins.elemAt names i}:Out";
          input = "${builtins.elemAt names (i + 1)}:In";
        }) (builtins.length names - 1);
      };
      "audio.channels" = 2;
      "audio.position" = [ "FL" "FR" ];
      "capture.props" = {
        "node.name" = "effect_input.${id}";
        "media.class" = "Audio/Sink";
        "priority.session" = prioritySession;
      };
      "playback.props" = basePlaybackProps;
    };
  };
in {
  services.pipewire.extraConfig.pipewire."60-bathys-eq" = {
    "context.modules" = [
      (sink {
        id = "bathys_eq";
        description = "Headphones (Bathys EQ)";
        target = null;
        prioritySession = 1200;
        extraPlaybackProps = {
          "bathys.target" = "dg60p";
        };
        nodes = [
          (preamp 0.631) # -4.0 dB
          (bq "c1" "bq_lowshelf" 105.0 0.70 (-0.3))
          (bq "c2" "bq_peaking" 642.0 0.24 (-3.5))
          (bq "c3" "bq_peaking" 831.0 1.99 7.1)
          (bq "c4" "bq_peaking" 4157.0 1.67 3.6)
          (bq "c5" "bq_peaking" 2185.0 3.03 4.3)
          (bq "c6" "bq_highshelf" 10000.0 0.70 0.7)
          (bq "c7" "bq_peaking" 86.0 0.96 (-0.3))
          (bq "c8" "bq_peaking" 199.0 1.78 0.5)
          (bq "c9" "bq_peaking" 2995.0 4.09 (-0.6))
          (bq "c10" "bq_peaking" 381.0 2.53 (-0.4))
        ];
      })
      (sink {
        id = "bathys_music";
        description = "Bathys music tilt (limusic)";
        target = "effect_input.bathys_eq";
        # Keep lower than real sinks so WirePlumber never auto-selects the
        # limusic-only tilt sink as the system default output.
        prioritySession = 50;
        nodes = [
          (preamp 0.944) # -0.5 dB
          (bq "bass" "bq_lowshelf" 150.0 0.70 4.5)
          (bq "treble" "bq_highshelf" 6000.0 0.70 2.5)
        ];
      })
    ];
  };

  # Tag the raw Avantree DG60P ALSA playback sink regardless of USB port, card
  # index, or `.2`/`.3` PipeWire name suffix, and keep its session priority
  # below `Headphones (Bathys EQ)` so reconnects do not bypass the EQ.
  services.pipewire.wireplumber.extraConfig."55-bathys-dg60p" = {
    "monitor.alsa.rules" = [
      {
        matches = [
          {
            "media.class" = "Audio/Sink";
            "alsa.components" = "USB0a12:4007";
          }
          {
            "media.class" = "Audio/Sink";
            "alsa.id" = "~DG60P.*";
          }
          {
            "media.class" = "Audio/Sink";
            "node.name" = "~alsa_output\\..*Avantree_DG60P.*";
          }
        ];
        actions = {
          "update-props" = {
            "bathys.hardware" = "dg60p";
            "node.description" = "Avantree DG60P (raw, use Bathys EQ)";
            "priority.session" = 100;
          };
        };
      }
    ];
  };

  # WirePlumber hooks:
  #  1. `linking/bathys-target`: dynamically binds `effect_output.bathys_eq` to
  #     whatever ALSA sink currently represents the Avantree DG60P (surviving
  #     USB disconnect/reconnect, port moves, card renumbering, and `.2` node
  #     suffixes). When the dongle is unplugged, stops linking cleanly without
  #     falling back to speakers or destroying the filter-chain.
  #  2. `linking/bathys-music`: routes Limusic through the V-shape tilt only
  #     when Limusic is headed for `Headphones (Bathys EQ)`, so it still follows
  #     the default sink to the speakers and elsewhere.
  services.pipewire.wireplumber.extraScripts."bathys-music.lua" = ''
    lutils = require ("linking-utils")
    cutils = require ("common-utils")
    log = Log.open_topic ("s-linking")

    local APP = "Limusic"
    local HEADPHONES = "effect_input.bathys_eq"
    local HEADPHONES_OUT = "effect_output.bathys_eq"
    local TILT = "effect_input.bathys_music"

    local function is_dg60p_sink (lnkbl)
      local props = lnkbl.properties
      if props == nil or props ["item.node.direction"] ~= "input" then
        return false
      end
      local node = lnkbl:get_associated_proxy ("node")
      local nprops = node and node.properties or props
      local media_class = nprops ["media.class"] or props ["media.class"]
      if media_class ~= "Audio/Sink" then
        return false
      end
      if nprops ["bathys.hardware"] == "dg60p" or props ["bathys.hardware"] == "dg60p" then
        return true
      end
      if nprops ["alsa.components"] == "USB0a12:4007" then
        return true
      end
      if nprops ["alsa.id"] == "DG60P" or nprops ["node.nick"] == "Avantree DG60P" then
        return true
      end
      local card_name = nprops ["alsa.card_name"] or ""
      if string.find (card_name, "Avantree DG60P", 1, true) ~= nil then
        return true
      end
      local node_name = nprops ["node.name"] or props ["node.name"] or ""
      if string.find (node_name, "^alsa_output%.") ~= nil
          and string.find (node_name, "Avantree_DG60P", 1, true) ~= nil then
        return true
      end
      return false
    end

    SimpleEventHook {
      name = "linking/bathys-target",
      before = "linking/find-defined-target",
      interests = {
        EventInterest {
          Constraint { "event.type", "=", "select-target" },
        },
      },
      execute = function (event)
        local source, om, si, si_props, si_flags, target =
            lutils:unwrap_select_target_event (event)
        if si_props == nil then
          return
        end
        local node = si:get_associated_proxy ("node")
        local nprops = node and node.properties or si_props
        local is_bathys_out = (si_props ["node.name"] == HEADPHONES_OUT)
            or (nprops ["bathys.target"] == "dg60p")
        if not is_bathys_out then
          return
        end

        local dg60p = nil
        for lnkbl in om:iterate { type = "SiLinkable" } do
          if is_dg60p_sink (lnkbl) and lutils.canLink (si_props, lnkbl) then
            dg60p = lnkbl
            break
          end
        end

        if dg60p ~= nil then
          log:info (si, "... routing Bathys EQ to live DG60P sink: "
              .. tostring (dg60p.properties ["node.name"]))
          si_flags.has_defined_target = true
          si_flags.has_node_defined_target = true
          si_flags.can_passthrough = false
          event:set_data ("target", dg60p)
        else
          -- Dongle is disconnected: stay unlinked and silent without
          -- falling back to speakers or destroying the filter-chain.
          log:info (si, "... DG60P not present; keeping Bathys EQ alive and waiting for reconnect")
          event:stop_processing ()
        end
      end
    }:register ()

    SimpleEventHook {
      name = "linking/bathys-music",
      after = "linking/get-filter-from-target",
      before = "linking/prepare-link",
      interests = {
        EventInterest {
          Constraint { "event.type", "=", "select-target" },
        },
      },
      execute = function (event)
        local source, om, si, si_props, si_flags, target =
            lutils:unwrap_select_target_event (event)
        if target == nil or target.properties ["node.name"] ~= HEADPHONES then
          return
        end
        local node = si:get_associated_proxy ("node")
        if node == nil or node.properties ["application.name"] ~= APP then
          return
        end
        local tilt = om:lookup {
          type = "SiLinkable",
          Constraint { "node.name", "=", TILT },
        }
        if tilt == nil then
          return
        end
        log:info (si, "... " .. APP .. " headed for the Bathys: via the music tilt")
        si_flags.can_passthrough = false
        event:set_data ("target", tilt)
      end
    }:register ()
  '';
  services.pipewire.wireplumber.extraConfig."60-bathys-music" = {
    "wireplumber.components" = [
      {
        name = "bathys-music.lua";
        type = "script/lua";
        provides = "custom.bathys-music";
      }
    ];
    "wireplumber.profiles".main."custom.bathys-music" = "required";
  };
}
