# ame: the live wallpaper

A moon over a ray-traced night sea in anime line art, with stars that bloom
into roses and HPPD-style visuals, one panorama across every monitor at 24
fps. It lives in its own repo, [blockgameentity/ame](https://github.com/blockgameentity/ame);
its README covers what it draws, how, the controls and the config file. This
page is how this flake uses it.

- **Input.** `flake.nix` takes `ame` (`github:blockgameentity/ame`, nixpkgs
  follows ours). `nix flake update ame` picks up new commits.
  `nix build .#ame` builds it; `nix build .#checks.x86_64-linux.ame-frames`
  renders real frames on lavapipe.
- **Either/or with the slideshow.** `desu.wallpaper.engine` (`home/ame.nix`,
  default `"ame"`); `"slideshow"` goes back to images (`slideshow.sh`).
  `home/wayfire.nix` points Wayfire's background at whichever is chosen.
- **Config.** `home/ame.nix` writes `~/.config/ame/config.toml`: fps 24, the
  palette from `palette.nix` (the accent is the moon and the roses; blush,
  the tokens' `constant`, is the night sun, which `sun = true` turns on), and the
  desk: each monitor's position, size and physical size in mm, which is what
  makes the panorama line up across DP-3, DP-2 and HDMI-A-2.
- **Laptop.** On the PRIME laptop the config sets `gpu = "integrated"` and
  `vulkan_drivers = "*radeon*"`, so the dGPU stays asleep; the Vega has no
  ray-tracing hardware and ame enables RADV's emulation itself.
- **Keys.** Super+Shift+W: `ame ctl calm toggle`.
- **Lock screen.** ame keeps `$XDG_RUNTIME_DIR/wayfire-wallpaper/<output>`
  pointing at a calm snapshot of each monitor, so `lock.sh` shows the sea.

Working on it: `cd ~/proj/ame && nix develop`, then
`cargo build --release`; `ame ctl quit` and start `target/release/ame` to
try a build live. Push, then `nix flake update ame` here.
