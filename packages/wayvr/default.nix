# nixpkgs' WayVR with a fix for screens that stay blank or freeze: its ScreenCopy
# thread waited for events that only it could read, and could wait forever.
# Upstream main (December 2026) still has the bug.
{ wayvr }:
wayvr.overrideAttrs (old: {
  patches = (old.patches or [ ]) ++ [ ./screencopy-hang.patch ];
})
