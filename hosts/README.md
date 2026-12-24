# Hosts

One directory per machine. `flake.nix` builds every host through `mkHost`, which
provides three inputs:

| Input | File | Contents |
| --- | --- | --- |
| shared baseline | `modules/base.nix` | flakes, `nh` (`NH_FLAKE=/etc/nixos`) |
| hardware description | `hosts/<name>/hardware-configuration.nix` | committed, reviewed layout |
| host policy | `hosts/<name>/configuration.nix` | timezone, services, users, firewall |

All three hosts are live: `desu` (server, stable channel), `desktop` and `laptop`
(unstable). Each `hardware-configuration.nix` is committed with a deliberate
UEFI + btrfs subvolume layout - no `@docker`/`@lib` outside the server, LUKS on
the laptop, a shared ESP with Windows on the desktop - so treat these files as
reviewed config, not as raw generator output.

See [desktop cooling](desktop/cooling.md) for OMEN fan control, CPU thermal limits and verification.

## Adding a host

1. Install the machine with the plain NixOS ISO.
2. Generate the hardware description into a scratch directory on the target
   machine, then diff it against the committed file:
   ```sh
   nixos-generate-config --root /mnt --dir /tmp/hw
   diff -u /tmp/hw/hardware-configuration.nix /etc/nixos/hosts/<name>/hardware-configuration.nix
   ```
   (`mkHost` imports `hosts/<name>/hardware-configuration.nix`; the flake is
   likewise evaluated from a checkout at `/etc/nixos`.) Never copy another
   host's hardware file: disk UUIDs and kernel modules differ. Do not paste the
   generator output over a committed file - it does not know about
   `neededForBoot`, the subvolume set, LUKS or `compress=`.

   On a machine that is not NixOS yet, the same command runs from a live ISO, or
   from any distro with Nix:
   ```sh
   nix shell nixpkgs#nixos-install-tools -c nixos-generate-config --show-hardware-config
   ```
   (`--show-hardware-config` prints and writes nothing. It reads the running
   machine's `/proc` and `/sys`, so it describes the machine it runs on - and it
   aborts on btrfs bind mounts such as a user-local `/nix/store`.)
3. Write `hosts/<name>/configuration.nix` with that machine's policy. Do not
   re-import `hardware-configuration.nix` or `modules/base.nix`; `mkHost` does.
4. Enable the output in `flake.nix` (note the full attribute path - `laptop = ...`
   at that spot would create a top-level `outputs.laptop`, not a NixOS config):
   ```nix
   nixosConfigurations.<name> = mkHost { hostName = "<name>"; };                    # nixos-unstable
   # nixosConfigurations.<name> = mkHost { hostName = "<name>"; channel = "stable"; };  # nixos-26.05
   ```
   Long-lived servers belong on `stable`; workstations stay on the default
   (unstable). The channel also selects the matching Home Manager release, so do
   not mix `channel = "stable"` with the unstable home-manager input.
5. Evaluate before deploying:
   ```sh
   nix eval .#nixosConfigurations.<name>.config.system.build.toplevel.drvPath
   nh os switch        # runs as your user, calls sudo itself; NH_FLAKE=/etc/nixos, provided by modules/base.nix
   ```

Hosts that need extra modules (for example the server's disposable CI runners)
pass them through `mkHost { modules = [ ... ]; }` instead of editing the flake's
shared module list.

Graphical machines additionally import `modules/graphical.nix` in their
`configuration.nix`; it pulls in ghostty, the Nerd Font default and the
`home/graphical.nix` profile. Servers skip it and keep only `home/shared.nix`
(shell, prompt, git).

## macOS hosts (nix-darwin)

`hosts/macbook` is a nix-darwin machine, built by `mkDarwin` in `flake.nix` instead
of `mkHost`: `modules/darwin.nix` replaces `modules/base.nix`, there is no
`hardware-configuration.nix`, and the Home Manager profile is `home/shared.nix` plus
`home/darwin.nix`. `hosts/mac` is unrelated: the CI runner, evaluated as
`darwinConfigurations.ci-mac`. Bootstrap and daily use: `docs/macos.md`.

## WSL host

`hosts/wsl` is NixOS as a WSL2 distribution on the desktop's Windows install: a
terminal-only dev box with `home/shared.nix` (fish, git, Rust) plus Claude Code.
It is an ordinary `mkHost` host on the unstable channel, with three differences:

- `nixos-wsl.nixosModules.default` (flake input `nixos-wsl`) replaces the
  bootloader, initrd and kernel with WSL's, so `hardware-configuration.nix` is
  deliberately empty. Do not run `nixos-generate-config` there.
- Tailscale is off (`lib.mkForce false` over `modules/base.nix`): the Windows
  client already puts the tailnet in reach of WSL2, and a second `tailscaled`
  would register a duplicate node and fight it over routes and DNS.
- The Windows PATH is kept out of `$PATH` (it is in `$WSLPATH`) so fish
  completion does not scan `/mnt/c`. Windows programs still run by full path.

### Bootstrap

Needs WSL 2.4.4 or later for `--install --from-file`. In PowerShell:

```powershell
wsl --update
Invoke-WebRequest https://github.com/nix-community/NixOS-WSL/releases/latest/download/nixos.wsl -OutFile $env:TEMP\nixos.wsl
wsl --install --from-file $env:TEMP\nixos.wsl --name NixOS
wsl --set-default NixOS
wsl -d NixOS
```

The image logs in as `nixos` and has flakes off. Inside it, clone the repo and
build this host. The token for the private inputs (`cheesetool`, `renai`; see
`docs/cheesetool-reseed.md`) is passed through the environment only, because the
`nixos` home directory is left behind by the rename below:

```sh
export NIX_CONFIG='experimental-features = nix-command flakes'
nix shell nixpkgs#git nixpkgs#gh --command gh auth login
export NIX_CONFIG="$NIX_CONFIG
access-tokens = github.com=$(nix shell nixpkgs#gh --command gh auth token)"
sudo mv /etc/nixos /etc/nixos.wsl-default
sudo install -d -o nixos -g users /etc/nixos
nix shell nixpkgs#git nixpkgs#gh --command gh repo clone blockgameentity/nixos-config /etc/nixos
# `boot`, not `switch`: this generation renames nixos -> desu (wsl.defaultUser),
# and NixOS-WSL documents that switching live can leave the new account misconfigured.
sudo env NIX_CONFIG="$NIX_CONFIG" nixos-rebuild boot --flake /etc/nixos#wsl
exit
```

Back in PowerShell, apply the new generation the way NixOS-WSL documents for a
user rename (start once as root, then restart):

```powershell
wsl -t NixOS
wsl -d NixOS --user root exit
wsl -t NixOS
wsl -d NixOS        # now logs in as desu, in fish
```

As `desu`, store the token for later rebuilds (mode 0600, never in this repo).
`/etc/nixos` keeps its owner, since both accounts are uid 1000:

```sh
gh auth login
mkdir -p ~/.config/nix && umask 077
echo "access-tokens = github.com=$(gh auth token)" >> ~/.config/nix/nix.conf
nh os switch        # from now on, as on every other host
```
