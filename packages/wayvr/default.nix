# nixpkgs' WayVR with
# - a fix for screens that stay blank or freeze: its ScreenCopy thread waited for
#   events that only it could read, and could wait forever. Upstream main (December
#   2026) still has the bug.
# - no logo and greeting on the dashboard. Its pages are built in, a theme cannot
#   replace them.
{ wayvr }:
wayvr.overrideAttrs (old: {
  patches = (old.patches or [ ]) ++ [
    ./screencopy-hang.patch
    ./plain-home.patch
  ];
})
