# VR: Valve Index on Monado

[`modules/vr.nix`](../modules/vr.nix), desktop only. Monado replaces SteamVR's
compositor. SteamVR stays installed: its lighthouse driver does the tracking and
its Room Setup defines the floor. OpenVR games (VRChat) reach Monado through
xrizer.

## First time

1. Install SteamVR. **Before switching to this configuration**, turn everything
   on and run Room Setup. Afterwards the module points OpenVR at xrizer.
2. `nh os switch`, then restart Steam.
3. VRChat > Properties > Compatibility: `proton-desu`. Launch options:
   `PROTON_USE_WAYLAND=1 %command%`; the rest comes from `modules/vr.nix`.
4. Start VR once with every controller and tracker on, so they are remembered.

To run Room Setup again: `systemctl --user stop monado.service monado.socket`,
delete `~/.config/openvr/openvrpaths.vrpath`, start SteamVR. The next Monado
start puts the file back (`systemctl --user start monado.socket monado.service`).

## What happens by itself

Starting a VR game starts Monado through its socket, or start it by hand with
`systemctl --user start monado`. With it come WayVR (`wayvr.service`) and the
base stations over Bluetooth (`vr-base-stations.service`, about 15 s). Thirty
seconds after the last game is gone Monado exits, WayVR closes and the base
stations go to standby. `systemctl --user stop monado` does it at once. Controllers
and trackers switch off with it (`LH_STANDBY_ON_EXIT`); switch them on by hand, in any
order and at any time (see Remembered devices).

No screens in WayVR: `sets_on_watch` in `~/.config/wayvr/conf.d/zz-saved-config.json5`
must be `false` (Dashboard > Settings > Sets on watch). The watch then has a button
per monitor; otherwise it only has numbered sets, which may be empty. WayVR captures
monitors itself (capture method Auto), so the desktop portal and its picker play no
part.   `packages/wayvr` patches a WayVR bug that left those screens blank or frozen (its
  capture thread could wait forever for events that only it could read), makes it
  exit cleanly on `SIGTERM` instead of timing out during Monado teardown, drops
  the dummy 0.001-scale watch quad submitted on every refresh when overlays are
  hidden (Monado cleanly retires delivered layers on 0-layer frames), and builds
  without unused OpenVR or Whisper support.

Theme: [`home/wayvr.nix`](../home/wayvr.nix) sets the Renai palette and our watch, with
music buttons (playerctl) in place of the clocks of two other cities. The watch is a patch
on WayVR's own layout; if an update of WayVR breaks it, the build fails and
`home/files/wayvr/watch.patch` has to be redone. Look at a layout without the headset:
`TESTBED=dashboard PALETTE=renai.json uidev`, or `TESTBED=/path/to/watch.xml`.

## Microphone

`vr-mic.service` follows Monado: the Index microphone becomes the default, and the
one from before (the Scarlett) comes back when Monado stops. A microphone picked by
hand during VR is left alone. Games with their own microphone setting ignore the
default.

The Index microphone sends pure silence until the headset's DisplayPort audio has
run, so the service plays silence to it all the time. It holds that output, so the
Index speakers cannot be used from PipeWire meanwhile; stop the service for that.

## Our Monado

[`packages/monado`](../packages/monado/default.nix) builds the `desu` branch of
[our fork](https://github.com/blockgameentity/monado): upstream main plus a few
commits, rebased when we update. Its `main` branch is untouched upstream.

- Vblank lock: frames aim for the headset's real vblank. The driver's
  vblank events (`VK_EXT_display_control`) are exact but wake us late on a busy
  machine, so they are filtered, and no two frames may aim for the same vblank.
  Measured on the Index at 90 Hz: 0.01 ms spread around the real vblank with CPU
  and GPU fully loaded.
- Full queue: one frame that missed its vblank used to leave the queue to the
  headset full, so every later frame was shown one refresh (11 ms) late, for up to
  75 s at a time (December 2026). Monado now leaves out one refresh to empty it. The
  journal counts it: `emptied the queue N times`.
- Remembered devices: Monado and xrizer read the device list once, so
  devices had to be on first. This stores each one in
  `~/.config/monado/steamvr_lh_devices.tsv` and registers it at start even if it
  is off; it goes live when it wakes up. A new device needs one start with it on.
  Delete the file to forget devices that are gone.
- Trackers never take a hand. Monado gives out the hands once, at start. A
  tracker used to get the hand of a controller that was still off: both
  controllers tracked, but one had no input until Monado restarted. Check
  `In roles:` in the journal, `left` and `right` must both be Knuckles.
- Idle with overlays: lets Monado count as idle while WayVR runs.
- App pacing: a frame a little over 11.1 ms no longer drops the game to half
  rate, at the cost of 4-8 ms more latency. It goes by the game's whole loop:
  half of VRChat's work comes after it delivers a frame, and counting only the
  part before held a 15 ms loop at 45 fps (December 2026). Replaying that session
  gives 60-78 fps where it ran at 44-56; crowds that need over 22 ms per frame gain
  little. The time kept for compositing grows when frames need it, up to 70% of a
  refresh: at 50%, 4-5% of the headset's own frames missed their refresh.
- Lens mask: games skip the 15% of each eye the Index lenses never show.
  `LH_HIDDEN_AREA_MESH=0` turns it off if black edges are visible.
- Motion smoothing (experimental): `XRT_COMPOSITOR_MOTION_SMOOTHING=1`
  in `modules/vr.nix` moves things along in repeated frames, front edges included.
  Outlines of moving objects may still smear, and it helps less when the GPU is the limit.
  If the newest motion is not ready it uses the one before. Motion up to
  `XRT_SMOOTHING_MAX_PIXELS` (160) counts; at 48, the limit until December 2026,
  anything over about 8 m/s at 2 m was not smoothed. Resolve runs on a dedicated
  non-realtime async compute queue so smoothing never contends on `main_queue` or
  triggers NVIDIA RT runlist restarts.
- Unused camera/SLAM/other-HMD drivers (OpenCV, ONNXRuntime, GStreamer, RealSense,
  Libsurvive, UVC/V4L2, SDL2) are disabled in `packages/monado` to keep RSS and
  shared-library load minimal.
- `XRT_METRICS_MAX_MB` (512, about 6 hours) bounds the frame timing recording. The
  last session is in `~/.local/state/monado/last-session.pb`; `tools/vr-report` in the
  fork reads it. A longer session also has `last-session.pb.old`, the part before.

## Do not use VK_EXT_present_timing

Upstream merge request 3128 paces from the times this extension reports. On
NVIDIA 620.85.02 with a leased display those are wrong: given a target time the
driver returns that same time as the "actual" one, and without a target the times
have no relation to the vblank. Monado then follows its own echo and drifts up to
5 ms off the real vblank, visible as heavy jitter (December 2026). Before trying
it again, compare its times with the vblank events.

## Freezes while programs start on the GPU

Every program that opens or closes the GPU (a test run, `nvidia-smi`, a
screenshot tool) holds a lock of the whole NVIDIA driver for a moment, up to 20 ms.
Monado waited for it in two places, and the headset picture stood still for
60-200 ms at a time in a crowded world (December 2026):

- It made and freed a driver object on every frame to learn the time of the
  vblank. Our fork now asks 24 times at the start and then twice every 1 to 30
  seconds, and works out the display's exact period in between.
- Its realtime GPU queue makes the driver call "restart runlist" after every
  submit, about six times a frame. Our driver patch
  ([`packages/nvidia-patched.nix`](../packages/nvidia-patched.nix)) skips
  the call while the lock is taken. It needs a reboot to be active.

A long-running program that uses the GPU is fine; starting one many times is not.
`~/.local/share/vr-test/gpu-stall/with.sh` on `desktop` measures this: a test
client in Monado while four short GPU programs start over and over.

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

`U_PACING_COMP_MIN_TIME_MS` (`1.5` ms) paired with `U_PACING_COMP_TIME_FRACTION_PERCENT`
(`13.5`, overriding the 20% / 2.22 ms default) sets the floor for the fork's adaptive
compositor time. With `gpuMinClock` active, compositing takes ~0.3 ms GPU / ~1.4 ms
total, and `adapt_comp_time` grows immediately up to 70% of a frame if any frame runs
late. `U_PACING_APP_USE_MIN_FRAME_PERIOD=1` enables the fork's anti-half-rate app
pacer so frames slightly over 11.1 ms keep their slot instead of dropping to 45 fps.

`XRT_METRICS_FILE=<path>` records the timing of every frame (protobuf).

`vr-threads report` shows what VRChat's threads did in the last session, per 5 minutes:
how busy its main thread was, how long it waited for a free CPU or the disk, and how
often it waited while every Unity worker was busy. A high last number means more
`gameCpus` would help; a main thread near 100% means only a faster core or fewer
avatars will. It also lists the GPU's load, power and clock and how much of the load is
VRChat's: a GPU near 100% means a lower render scale would help. `P-MHz` is the clock of
the fastest core the game may use: well under 5500 means the power limit holds it back.

The journal should say `Created pacer (non-feedback version aka "fake")`. The name
only means that the driver reports nothing about shown frames; the pacer does run
on the real vblank.

90 Hz is the best mode for VRChat here. A frame that misses a refresh waits for the
next one: at 144 Hz (6.9 ms) its 9-10 ms frames are shown after 13.9 ms, so it ran
at 71-76 fps.

`XRT_COMPOSITOR_SCALE_PERCENTAGE` is the render resolution per axis; upstream caps
it at 200, our fork at 300. Average RTX 4090 load in a nearly empty world, all at
about 87-90 fps:

| scale | GPU | video memory |
|---|---|---|
| 140 (default) | 37% | 5.2 GB |
| 200 (ours) | 60% | 6.5 GB |
| 240 | 63% | 6.9 GB |
| 280 | 80% | 8.1 GB |

Leave room: the compositor needs the GPU at every refresh, and crowded worlds need more.
In a 4-hour session at 240 (December 2026) VRChat ran at 48 fps on average, and the GPU
alone took over 10 ms for 26-46% of the frames, so it is 200 now. The freezes over 0.2 s
were mostly VRChat's own CPU work while an avatar loaded; its limit on how many avatars
are shown is what helps there.

## Our xrizer

[`packages/xrizer`](../packages/xrizer/default.nix) builds the `desu` branch of
[our fork](https://github.com/blockgameentity/xrizer): upstream main plus fixes to the frame
timing it reports to games, stalls in `SetTrackingSpace` and event polling, a
crash when a session restarts, a Vulkan swapchain destination barrier fix
(`TRANSFER_WRITE` + `UNDEFINED` on full-eye overwrite), single batched
`vkQueueSubmit` for Left+Right eye copies, single-call `xrLocateViews` with
cached `VIEW` space (cutting 4 `locate_views` IPC calls/frame to 1), and
zero-allocation steady-state `end_frame` / view-cache paths. Its `main` branch is untouched upstream.

## Our Proton

[`packages/proton-desu`](../packages/proton-desu/default.nix) is `proton-desu` in Steam: the
official GE-Proton, which plays VRChat's videos and streams (RTSP, HLS, YouTube) and has
native Wayland, with three changes. It replaced the Proton-RTSP fork in January 2027.

- DXVK that compiles shaders without stopping the game, see "Avatar freezes".
- A rebuilt `ntdll.so` that starts processes without copying the game's page
  tables. The copy froze VRChat for 0.3 s at each video lookup. From a 3 GB test
  program the median start went from 165 to 11 ms, and the worst freeze of another
  thread from 263 to 28 ms (measured with the fork).
- Only games that come with OpenVR or OpenXR ask for a headset. Steam runs a small
  Windows program with our Proton every time it starts, and Proton asked Monado's socket
  for it: starting Steam turned on the headset and the base stations. VRChat's desktop mode
  (`--no-vr`) does not ask either. `PROTON_VR=1
  %command%` is for a VR game it does not recognize, `PROTON_VR=0 %command%` for a game
  with optional VR that should stay on the desktop. Other Proton versions still wake Monado.

`ntdll.so` is prebuilt and only fits this release: when updating Proton, run
[`build-ntdll.sh`](../packages/proton-desu/build-ntdll.sh).

If VRChat hangs before its window appears, look for a `wine64-preloader` crash with
SIGSYS in `coredumpctl`. That is a Wine bug with rare load addresses, which
`vm.mmap_rnd_bits = 31` in `modules/graphical.nix` avoids.

## Monitors

The RTX 4090 has four display heads, and the ultrawide at 240 Hz seems to take two.
With all three monitors on the headset then stays dark, and Monado logs
`VK_ERROR_UNKNOWN` and `VK_TIMEOUT`. So Monado's start sets the ultrawide to 165 Hz
and its stop back to 240 (`vr-displays vr|desktop`). With a monitor off or unplugged
nothing changes.

Turning a monitor off or on freezes the headset for 3 s (`Flip event timeout` in the
kernel log), so `idle.sh` does not blank the ultrawide while Monado runs.

## While VR runs

[`modules/vr-performance.nix`](../modules/vr-performance.nix) follows
`monado.service` and undoes everything when Monado stops:

- P-cores are partitioned cleanly: Steam games get physical P-cores 0-5
  (CPUs 0-11, paired with `WINE_CPU_TOPOLOGY=6:0,2,4,6,8,10` so Wine uses only
  one thread per physical core with zero SMT contention), while Monado, WayVR,
  and the pinned `xhci_hcd` (CPU 12) and `nvidia` (CPU 14) interrupts get
  physical P-cores 6-7 (CPUs 12-15) so Monado's `SCHED_FIFO` compositor threads
  and GPU/USB IRQs never preempt VRChat's main loop. All P-cores run with
  energy preference `performance`, HWP dynamic boost enabled, and the full
  5.6 GHz ceiling; idle P-cores stay free to enter deep C-states inside the
  125 W PL1.
- Every other user slice/scope (agents, Steam/`steamwebhelper`, `victory.slice`,
  `icebreaklive.slice`, Electron, terminals, transient `run-*.scope`), the login
  `session-*.scope` (Wayfire, Firefox, Ghostty, ironbar; with higher `cpu.weight`
  200 so WayVR desktop peeking stays responsive), background `system.slice`
  daemons (`nix-daemon`, `sccache-dist-server`, `attic-upload`, `tailscaled`,
  `systemd-journal-upload`, Prometheus exporters, `hub-capacity`), and unbound
  kernel workqueues (`/sys/devices/virtual/workqueue/cpumask`, keeping
  `kcryptd`/`btrfs-endio`/`writeback` off P-cores) are confined to the E-cores
  (CPUs 16-27) via cgroup v2 `cpuset` (instantaneous on `fork()`, no polling
  escape window). E-cores are capped at 1.1 GHz so the board's 125 W PL1 stays
  available for VRChat's active P-cores.
- `vr-minimize-mirror.service` follows `monado.service` and automatically
  minimizes VRChat's 2D desktop mirror once via Wayfire IPC when it maps (VRChat
  ignores `-screen-width`/`-screen-height` and forces a fullscreen 2D mirror,
  which cost Wayfire ~47% of a P-core; minimizing drops Wayfire to ~15% without
  stalling Wine's Wayland loop, and leaves desktop VRChat untouched).
- Up to 18 GB of a game's memory plus Monado (512 MB) and WayVR (256 MB) cannot
  be swapped out (`memory.min`; with `memory.low` 1.2 GB of VRChat still was,
  and Monado swapped 58.7 MB without it).
- `app.slice` loses its shared `memory.high` while individual background slices
  get their own caps (8 GB for agent/CI units, 4 GB for other slices/scopes) so
  VRChat never reclaims for them and several GB stay free to keep `kswapd0` and
  page compaction quiet.
- Always on, not only in VR: the NVIDIA module allocates its screen-update state
  with `kvzalloc` ([`packages/nvidia-patched.nix`](../packages/nvidia-patched.nix)),
  and the kernel starts freeing memory at 1 % left instead of 0.1 %. Before that,
  Wayfire's screen updates made the kernel kill a process 19 times between
  2026-12-23 and 27, once in the middle of a VR session.
- Transparent Huge Pages switch to `madvise` during VR to prevent proactive
  `kcompactd` defrag wakeups from background builds.
- `scx_bpfland` is paused. With many jobs on the E-cores it stalled tasks for 5
  seconds, and the kernel removed it.
- The GPU core clock is held between 2235 and 2700 MHz and the power limit drops
  from 450 to 380 W. Locked up to the 3105 MHz top bin, the card twice fell off the
  bus (Xid 79) seconds after VRChat started. `nvidiaPersistenced` is enabled
  in [`modules/desktop.nix`](../modules/desktop.nix) so the settings hold.
- Steam's NVIDIA shader cache is raised to 4 GB with cleanup disabled, `WINE_CPU_TOPOLOGY=6:0,2,4,6,8,10`
  exposes the 6 dedicated physical game P-cores to Wine/Proton (cutting Unity
  `Job.Worker` threads from ~24 to 5 with zero SMT or Monado/IRQ contention),
  and udev rules disable USB autosuspend on the Valve Index internal hubs and
  Watchman dongles.

VRChat is single-thread CPU-bound on Unity's main thread (~9-10 ms total CPU per
frame vs ~4.5-5.0 ms RTX 4090 GPU at 240% scale), so P-core clock and isolation
decide. Measured standing still in one world (medians, background work varied):

| | fps | missed frames |
|---|---|---|
| ordinary background work, before | 68 | 32% |
| the same with these settings | 90 | 0.3% |
| every CPU saturated, before | 20 | 98% |
| the same with these settings | 89 | 0.5% |

The energy preference does most of it: `balance_performance` left the P-cores at
3.7 GHz. Without an E-core cap, saturated builds took 160-175 W and tripped the
board's 125 W sustained limit (dropping P-cores to 4.37 GHz); capping E-cores at
1.1 GHz and letting idle P-cores sleep frees the package power budget for active
P-cores up to 5.6 GHz. At 253 W the CPU passed 95 °C within seconds.

With 80 players (2026-12-27) VRChat runs at about 54 fps, 18 ms of CPU per frame. Its
main thread spends about half of its time waiting for RAM. Two things that did not
help: other layouts of its threads on the cores (within 2%, or worse), and merging its
memory into 2 MB pages from outside (no free blocks, no change per player).

### Avatar freezes

VRChat stands still while DXVK compiles the shaders of a new avatar. From 2026-12-27 to
2027-01-01 `DXVK_CONFIG` held that to 2 threads, meant to protect VRChat's own threads.
In a 9 s freeze both ran at 100% while the main thread slept and four of the six game
cores were idle. In the hour before memory ran short, 69 of 73 s of freezes were in
5 s samples with shader compiling. Replaying 1032 recorded VRChat pipelines on the game
cores took 14.6 s with 2 threads and 6.5 s with 6.

Now VRChat does not wait at all. Our Proton has a DXVK that skips a draw until its
shaders are ready ([`dxvk-async.nix`](../packages/proton-desu/dxvk-async.nix)), so an
avatar appears piece by piece. In a test program that draws 40 new shaders at once, the
longest frame went from 500 ms to 3-6 ms, and all were visible after 0.5 s either way.
Those are E-cores at 1.1 GHz. On the game cores the longest frame is about 1 ms with the 4
compiler threads `modules/vr.nix` gives it, and 5-10 ms with 6. Not yet measured in VRChat
itself.

- `DXVK_ASYNC=0 %command%` in the launch options turns it off, for example if something
  stays invisible.
- It changes DXVK, not VRChat's files or memory. Its author knows of no ban for it, but
  says to use it with anti-cheat games at your own risk.
- E-cores do not help: at full clock they take 1.4 times as long per shader, and in VR
  they are capped at 1.1 GHz.
- Building DXVK for AVX2 does not help: 1.25 ms per frame of draw calls with and without.
  (It can be done: drop the `#error` in `util_bit.h` and pass
  `-Wa,-muse-unaligned-vector-move` for GCC bug 54412.)

`dxvk.enableGraphicsPipelineLibrary` is left alone too: `True` does not mean "on", it
turns off the optimized pipelines DXVK otherwise makes in the background.

Session of 2027-01-01 (3.5 h, 47 fps on average):

- With 30 players and no swapping it ran at 31-37 fps; the GPU was 50-70% busy and the
  main thread 85%. Several times the time VRChat takes to render a frame went from 4 to
  12 ms or back within a second at the same player count, which looks like a mirror or
  camera turned on or off; with it off the same crowd ran at 65-78 fps.
- Freezes over 0.2 s came with an avatar being set up three times as often as chance.
- A Unity Editor (16 GB) ran next to it with the cap on `app-t3code.slice` lifted. In the
  80-player world VRChat then had 8.5 GB in swap and stood still for 120 s out of 5
  minutes. The memory kept for games went from 12 to 18 GB after this.

Check: `systemctl status vr-performance` and, with a game running,
`grep Cpus_allowed_list /proc/$(pgrep -f 'VRChat\.exe' | head -1)/status`.
