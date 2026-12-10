# The Mac (`macbook`, nix-darwin)

The corp-mandated MacBook Air (Apple Silicon) runs macOS with
[nix-darwin](https://github.com/nix-darwin/nix-darwin) and the same Home Manager
profile as the NixOS machines. `darwinConfigurations.macbook` is built by `mkDarwin`
in `flake.nix` from:

| File | Role | NixOS counterpart |
| --- | --- | --- |
| `modules/darwin.nix` | Lix, GC, nh, Touch ID sudo, fish login shell, locale, fonts, Home Manager | `modules/base.nix`, `modules/maintenance.nix`, `modules/graphical.nix` (fonts) |
| `hosts/macbook/configuration.nix` | flake checkout path, input and battery settings, firewall, the few Homebrew casks | `hosts/laptop/configuration.nix` |
| `home/shared.nix` + `home/rust.nix` + `home/theme.nix` | fish, starship, git, gh, helix, lazygit, Rust toolchain, Renai colours | the same files |
| `home/darwin.nix` | the laptop's applications, Firefox skin, Homebrew on fish's PATH | `home/graphical.nix`, `home/gui-theme.nix` |
| `home/ghostty.nix`, `home/zed.nix`, `home/claude-code.nix`, `home/firefox-renai.nix` | shared with the laptop's graphical profile | the same files |

The Mac is meant to be the laptop on different hardware. It has the same shell,
editor, terminal, CLI tools and applications, and the same input, battery and
"no inbound logins" settings. Where the laptop's choice is Linux-only, the closest
macOS equivalent is used and noted in a comment. The only additions are Microsoft
Office and Maple, which are installed outside Nix.

## What is different from NixOS

- **Nix is Lix**, installed with <https://install.lix.systems> and then managed by
  nix-darwin (`nix.package = pkgs.lix`). Lix locks every flake input before it
  evaluates anything and rejects relative `path:` inputs. That is why
  `packages/invokeai` is loaded with flake-compat instead of being an input (see the
  comment in `flake.nix`). Do not add `path:./...` inputs again.
- **Every input is fetched, even ones the Mac never uses.** Under Lix the private
  `cheesetool` and `renai` inputs need `access-tokens` on the Mac too (README,
  "Private flake inputs").
- **Applications come from Nix** (`home.packages` in `home/darwin.nix`). Home
  Manager copies their `.app` bundles into `~/Applications/Home Manager Apps`, where
  Spotlight and Launchpad find them. The copy keeps a stable path, so macOS privacy
  (TCC) grants survive rebuilds.
- **Homebrew is only for what nixpkgs cannot build for macOS.** That is five casks:
  OBS, Steam, Prism Launcher, Microsoft Teams and the Tailscale app. macOS accepts
  Tailscale's network extension only from the vendor-signed app in `/Applications`.
  There are no formulae or taps. `onActivation.cleanup = "none"` for now; switch it
  to `"uninstall"` once nothing hand-installed is left, so that Homebrew holds
  exactly the listed casks.
- **Homebrew is on PATH after Nix** (`home/darwin.nix`), so the Nix copy of a tool
  always wins. Rust comes from Nix only, with no rustup (`docs/rust-development.md`).
- **Firefox** is `firefox-bin`. Home Manager's `programs.firefox` would replace
  `profiles.ini` and start an empty profile, so an activation step writes the
  laptop's Renai `user.js`, `userChrome.css` and `userContent.css` into every
  existing profile instead.
- **Zed**: only the Renai theme is merged into `settings.json`
  (`mutableUserSettings`). The file itself holds an API key and server addresses,
  so it must never enter this public repository.
- **Not managed:** keyboard layout (Danish, set in System Settings), FileVault
  (activation warns while it is off), the time zone (`systemsetup` needs Full
  Disk Access), and Microsoft Office and Maple.
- **The hostname is not changed.** The configuration is selected by name:
  `NH_DARWIN_FLAKE=/Users/desu/Desktop/nixos-config#macbook`.
- **The login shell** is set to `/run/current-system/sw/bin/fish` by an activation
  step (`dscl`), because nix-darwin only manages shells of users in
  `users.knownUsers`, and the admin account must never be listed there.

## First switch

The Lix installer has left Nix running but nix-darwin not yet activated
(`/run/current-system` does not exist).

1. Give Nix a GitHub token for the private inputs, in `~/.config/nix/nix.conf`
   (mode 0600; never in this repository). The `gh` login is enough on a workstation:

   ```console
   mkdir -p ~/.config/nix && umask 077
   echo "access-tokens = github.com=$(gh auth token)" >> ~/.config/nix/nix.conf
   ```

2. Build the system as your user, then switch with the `nh` it contains (nh builds
   unprivileged and only calls `sudo` to activate, so root never needs the token):

   ```console
   cd ~/Desktop/nixos-config
   nix build .#darwinConfigurations.macbook.system -o /tmp/darwin
   /tmp/darwin/sw/bin/nh darwin switch ~/Desktop/nixos-config#macbook
   ```

3. nix-darwin refuses to overwrite files the Lix installer wrote and lists them
   (expected: `/etc/nix/nix.conf`, `/etc/bashrc`, `/etc/zshrc`, maybe `/etc/zshenv`).
   Move exactly the listed files aside and repeat step 2:

   ```console
   sudo mv /etc/nix/nix.conf /etc/nix/nix.conf.before-nix-darwin   # and so on
   ```

4. Open a new terminal. The login shell is now fish. Home Manager moved the
   replaced dotfiles (`config.fish`, `starship.toml`, `btop.conf`, yazi, gh,
   `~/.cargo/config.toml`, fend) to `*.hm-backup`. Delete those once nothing is
   missing. Also remove `~/.config/ghostty/config.ghostty`: Ghostty loads it
   next to the managed `~/.config/ghostty/config`, so its old Gruvbox theme and
   `/opt/homebrew/bin/fish` command would override the Renai palette and the
   Nix fish.

## Day to day

```console
nh darwin switch             # build as you, activate with sudo (Touch ID works)
nh darwin switch --update    # also bump flake.lock
brew upgrade                 # the casks; rebuilds never upgrade them
nix develop .#stable         # Rust dev shells work on aarch64-darwin too
```

`darwin-rebuild switch --flake .#macbook` (as root, since nix-darwin 25.05) is the
fallback. Under `sudo`, root's own Nix config needs `access-tokens` for that.

The store is garbage-collected weekly (`--delete-older-than 30d`) and optimised by
launchd jobs, mirroring `modules/maintenance.nix`. `nix.settings.auto-optimise-store`
stays off: it is unsafe on macOS.

## Adding things

- A CLI tool: `home/shared.nix` if every machine should have it (check it builds on
  aarch64-darwin).
- A GUI app: add it to `home/graphical.nix` for the laptop and to `home/darwin.nix`
  for the Mac. Use a cask in `hosts/macbook/configuration.nix` only when nixpkgs has
  no working macOS build (`brew search --cask`).
- A macOS setting: `system.defaults.*` in the host file.

CI evaluates `darwinConfigurations.macbook` on every push (`.github/workflows/check.yml`).
