# VR: Valve Index on Monado

[`modules/vr.nix`](../modules/vr.nix), desktop only. Monado replaces SteamVR's
compositor. SteamVR stays installed: its lighthouse driver does the tracking and
its Room Setup defines the floor. OpenVR games (VRChat) reach Monado through
xrizer.

## First time

1. Install SteamVR. **Before switching to this configuration**, turn everything
   on and run Room Setup. Afterwards the module points OpenVR at xrizer.
2. `nh os switch`, then restart Steam.
3. VRChat > Properties > Compatibility: the Proton RTSP build. No launch options.
4. Start VR once with every controller and tracker on, so they are remembered.

To run Room Setup again: `systemctl --user stop monado.service monado.socket`,
delete `~/.config/openvr/openvrpaths.vrpath`, start SteamVR. The next Monado
start puts the file back (`systemctl --user start monado.socket monado.service`).

## What happens by itself

Starting a VR game starts Monado through its socket, or start it by hand with
`systemctl --user start monado`. With it come WayVR (`wayvr.service`) and the
base stations over Bluetooth (`vr-base-stations.service`, about 15 s). Thirty
seconds after the last game is gone Monado exits, WayVR closes and the base
stations go to standby. `systemctl --user stop monado` does it at once.

## Our Monado

[`packages/monado`](../packages/monado/default.nix) builds the `desu` branch of
[our fork](https://github.com/blockgameentity/monado): upstream main plus a few
commits, rebased when we update. Its `main` branch is untouched upstream.

- Vblank lock: frames aim for the headset's real vblank. The driver's
  vblank events (`VK_EXT_display_control`) are exact but wake us late on a busy
  machine, so they are filtered, and no two frames may aim for the same vblank.
  Measured on the Index at 90 Hz: 0.01 ms spread around the real vblank with CPU
  and GPU fully loaded.
- Remembered devices: Monado and xrizer read the device list once, so
  devices had to be on first. This stores each one in
  `~/.config/monado/steamvr_lh_devices.tsv` and registers it at start even if it
  is off; it goes live when it wakes up. A new device needs one start with it on.
  Delete the file to forget devices that are gone.
- Idle with overlays: lets Monado count as idle while WayVR runs.
- App pacing: a frame a little over 11.1 ms no longer drops the game to half
  rate, at the cost of 4-8 ms more latency. The time kept for compositing grows
  when frames need it.
- Lens mask: games skip the 15% of each eye the Index lenses never show.
  `LH_HIDDEN_AREA_MESH=0` turns it off if black edges are visible.
- Motion smoothing (experimental, off): `XRT_COMPOSITOR_MOTION_SMOOTHING=1` moves
  things along in repeated frames. Outlines of moving objects may smear, and it
  helps less when the GPU is the limit.
- `XRT_METRICS_MAX_MB` bounds the frame timing recording. The last session is in
  `~/.local/state/monado/last-session.pb`; `tools/vr-report` in the fork reads it.

## Do not use VK_EXT_present_timing

Upstream merge request 3128 paces from the times this extension reports. On
NVIDIA 620.85.02 with a leased display those are wrong: given a target time the
driver returns that same time as the "actual" one, and without a target the times
have no relation to the vblank. Monado then follows its own echo and drifts up to
5 ms off the real vblank, visible as heavy jitter (December 2026). Before trying
it again, compare its times with the vblank events.

## Horizontal tear line

NVIDIA's driver ignores vsync (FIFO) on the headset while any connected monitor
supports VRR, even if VRR is off. Frames are finished about 5 ms before the vblank, so the
picture changes halfway down the panel. Measured on 620.85.02: 257 frames per
second accepted on the 90 Hz headset with two swapchain images. No Vulkan or
`__GL_*` setting helped. `nvidia-modeset.conceal_vrr_caps=1` hides VRR support;
with it the same test stays at 90. It needs a reboot and turns VRR off for the
monitors too.

## Tuning

Monado takes the fastest mode by itself, so `XRT_COMPOSITOR_DESIRED_MODE` picks
90 Hz. The Index has 0: 90, 1: 80, 2: 120, 3: 144 Hz.

`U_PACING_COMP_MIN_TIME_MS` is how long before the vblank compositing starts. More
is safer against late frames, less gives the game more time.

`XRT_METRICS_FILE=<path>` records the timing of every frame (protobuf).

The journal should say `Created pacer (non-feedback version aka "fake")`. The name
only means that the driver reports nothing about shown frames; the pacer does run
on the real vblank.

## Our xrizer

[`packages/xrizer`](../packages/xrizer/default.nix) builds the `desu` branch of
[our fork](https://github.com/blockgameentity/xrizer): 0.6 plus fixes to the frame
timing it reports to games, a stall in `SetTrackingSpace` and a crash when a
session restarts. Its `main` branch is untouched upstream.

## While VR runs

[`modules/vr-performance.nix`](../modules/vr-performance.nix) follows
`monado.service`: Steam games are held to the P-cores (CPUs 0-15) and the GPU
core clock gets a floor of 2235 MHz. Both are undone when Monado stops.
`desu.vrPerformance.buildCpus = "16-27"` also holds builds (nix-daemon,
sccache-dist, cargo and friends) to the E-cores, at about half their speed.

Check: `systemctl status vr-performance` and, with a game running,
`grep Cpus_allowed_list /proc/$(pgrep -f 'VRChat\.exe' | head -1)/status`.
