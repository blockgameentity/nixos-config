# nixpkgs' WayVR with
# - a fix for screens that stay blank or freeze: its ScreenCopy thread waited for
#   events that only it could read, and could wait forever. Upstream main (December
#   2026) still has the bug.
# - no logo and greeting on the dashboard. Its pages are built in, a theme cannot
#   replace them.
# - clean exit on SIGTERM without waiting for an OpenXR request_exit round-trip
#   while Monado is already tearing down.
# - no dummy 0.001-scale watch quad on every refresh when overlays are hidden:
#   Monado's discard_frame now cleanly retires delivered layers on 0-layer frames.
# - OpenVR and Whisper disabled (we run OpenXR on Monado and no Whisper model).
{ wayvr }:
(wayvr.override {
  withOpenVR = false;
  withWhisper = false;
}).overrideAttrs (old: {
  patches = (old.patches or [ ]) ++ [
    ./screencopy-hang.patch
    ./plain-home.patch
    ./clean-shutdown.patch
    ./no-dummy-watch.patch
  ];
})
