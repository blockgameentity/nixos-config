# What remains

Written against the current repository state: five NixOS hosts (server `desu`, workstations
`desktop` + `laptop`, build worker `worker`, and `wsl`) with Limine, btrfs subvolumes, and zswap
on bare metal, plus LUKS and Secure Boot/TPM2 (`desu.trustedBoot`) on both workstations.

## Done

- **Bootloader**: Limine on bare-metal NixOS hosts (`maxGenerations = 10`), systemd-boot removed. The
  migration/cleanup path for a machine that still boots systemd-boot is in the README.
- **Disk layouts**: server `@ @nix @home @root @srv @cache @log @tmp @docker @lib`; desktop and
  laptop the same set without `@docker`/`@lib`. LUKS2 on both workstations, with LVM only on the
  laptop so it gets a swap block device for hibernation. Mount tables are committed per host and
  are meant to be diffed against `nixos-generate-config`, not replaced by it.
- **Memory**: `modules/memory.nix` - zswap (zstd, 25% pool, shrinker), zram banned as a hard
  assignment, swap file per host except the laptop's swap LV. Sizes: desktop 64 GiB, server
  32 GiB, laptop 32 GiB LV.
- **Session**: Ly -> Wayfire on both workstations with the account password at the greeter (no
  autologin: it is what lets `pam_gnome_keyring` unlock the login keyring), Danish
  keyboard everywhere including the initrd LUKS prompt, English language, DKK + `DD-MM-YYYY` +
  24h dates, Wayland-only environment variables, PipeWire/rtkit audio.
- **Desktop GPU**: RTX 4090 forced as the primary GPU (no PRIME offload or sync, NVIDIA vendor
  libraries via session variables).
- **Laptop hardware**: AMD microcode, MT7921 wifi + MediaTek Bluetooth, libinput, upower,
  power-profiles-daemon, fwupd; RTX 3060 alone (MUX set to discrete, iGPU off, no PRIME), panel at 165 Hz.
- **Remote access**: OpenSSH servers are disabled on the workstations; their clients remain.
  The server accepts only Tailscale SSH, subject to tailnet policy.
- **CI gates**: `checks.config-eval` evaluates all five NixOS hosts (`desu`, `desktop`, `laptop`,
  `worker`, `wsl`), plus the preflight, storage, and hosting eval/unit tests.
- **Maintenance & backups**: `modules/maintenance.nix` runs weekly store GC and store optimisation on
  every NixOS host via `modules/base.nix`. On `desu`, `modules/backup.nix` runs nightly encrypted
  restic backups to `/srv/bulk/backups/desu` using read-only btrfs snapshots (for near-zero service
  downtime), nightly `pg_dumpall` dumps, and `--read-data-subset=5%` verification.
- **Trusted boot**: `modules/trusted-boot.nix` (Secure Boot via `sbctl` + TPM2 LUKS unlock) is
  enabled on `desktop` and `laptop` (`hub trusted-boot`).
- **Security scaffolding** (unchanged, still valid): nft policy with public HTTP/Cloudflare-only
  ingress, disposable KVM runners, `scripts/preflight.py` secret/permission checks, nix-darwin
  runner config.

## Server migration gates

- TTML and SPAR image references are pinned in `hosts/desu/local.nix`; no placeholder remains.
- Four CI pools use separate root-only tokens. Organization groups must explicitly exclude public
  repositories and untrusted fork workflows. Public `nixos-config` checks use GitHub-hosted runners.
- Provision the files required by `scripts/preflight.py`, outside Git. Restic backups activate once
  `/var/lib/secrets/restic-password` is provisioned (`sudo bulk-cloud-setup`); until then the timer
  skips cleanly via `ConditionPathExists`.
- Verify a fresh quiesced off-host Overleaf/SPAR backup immediately before any destructive reinstall.
  Fluxer starts fresh; do not restore its old database or volumes. Never write the reseed endpoint ID
  into this public repository.
- Workstations have no SSH server; only the server accepts Tailscale SSH. Verify that from a second
  device before removing rescue access. The server's Intel/NVMe/Realtek hardware report matches the
  committed configuration; the final NixOS target still needs a post-partition hardware diff.
- Four CI VMs use 8 GiB each on the 48 GiB host. Build the complete server closure, pass preflight,
  run the acceptance checks, and repeat them after reboot.
- The private cheesetool flake needs a narrow read-only token on trusted local and CI builds. Public
  untrusted fork builds must not receive that token.

## Blocking the workstation installs (needs the machines)

1. Partition + LUKS passphrase + `nixos-install` on each machine (README has the exact commands
   per host). Desktop: the ESP is shared with Windows and must not be reformatted.
2. Accounts need a password hash for the greeter and sudo to work (`users.users.desu.hashedPasswordFile`,
   same pattern as `hosts/desu/local.nix`). Without it the account is locked. It is the **only**
   secret either workstation needs: write it to `/mnt/var/lib/secrets/desu-password-hash`
   (root:root 0600) while the target is still mounted at `/mnt`.
3. Commit (or at least `git add`) before installing. The flake copies the git tree, not the
   working directory: anything ignored by `.gitignore` never reaches the store, and a clean
   clone obviously has no uncommitted work. A half-committed `services/` or `hosts/` change is
   the easiest way to install something different from what you reviewed.
4. Laptop: verify `systemctl hibernate` ends in a real resume, not a cold boot.
5. Desktop: after a Windows update, confirm `Windows Boot Manager` is still in the boot order
   (Windows rewrites it; fix with `efibootmgr -o`, do not delete the entry).
6. First boot on each machine per README "Acceptance tests / backups", and walk
   `docs/wayfire.md`'s checklist once on real hardware: the session, ironbar, the OLED mode
   staging, voice/screenshare and one Steam launch.

## Open by choice

- **Desktop environment / compositor**: Wayfire 0.11, packaged in blockgameentity/pkgs (`pkgs/wayfire`) and
  imported by both workstations. nixpkgs still ships 0.10.1, so the pin and its upstream patch
  are local; `docs/wayfire.md` carries the defect list, the display-ownership model and the
  acceptance checklist. Plasma is no longer configured anywhere.
- **Secure Boot on servers**: off on `desu` and `worker` (enabled on `desktop` and `laptop` via
  `modules/trusted-boot.nix`).
- **Server LUKS**: planned for the separate new data pool; the existing boot pool is unchanged
  until physical migration is approved. Interactive unlocking is required unless a later reviewed
  remote/TPM design is selected.
- **Hibernation on desktop/server**: not configured (btrfs swap file); laptop only.
- `nixos-generate-config` aborts on the CachyOS installs because `/nix/store` is a btrfs bind
  mount there. It works from a NixOS ISO or with `--root /mnt`; the committed hardware files are
  the reference to diff against either way.
