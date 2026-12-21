# hub: the machines as one system

[hub](https://github.com/blockgameentity/hub) is one command on every
machine. It knows them all (`modules/hub-nodes.nix`) and which one it is
running on (`home/hub.nix` writes `$HUB_CONFIG`). Commands that need the
hub's state (such as waking machines) run on desu; from anywhere else they
are forwarded over Tailscale SSH.

| Machine | Role | |
| --- | --- | --- |
| desu | hub | Always on. Runs services, CI and the cache. |
| worker | worker | The old DDR3 box. Runs mutations, prebuilds workstation generations and sleeps when idle. |
| desktop, laptop | client | Forward to the hub. |

```
hub nodes              # who is up, asleep or off, and what each is running
hub wake worker        # Wake-on-LAN from desu, then wait until it answers
hub wake desktop       # the desktop too (enp3s0; BIOS wake-from-LAN on)
hub deploy [NODE]      # build the pushed commit there, switch, roll back if it drops off the tailnet
hub deploy desu --rollback
hub build -- --release # cargo build with every machine's cores (sccache-dist)
hub capacity           # what each machine has free for builds right now
hub logs laptop -f -u attic-upload   # any machine's journal, kept on desu
hub clip copy / paste  # one clipboard for all machines (Super+Alt+C / V)
hub send FILE --to laptop            # Taildrop; without --to: a link on i.desu.re
hub join               # once per machine: its secrets from desu
hub trusted-boot       # Secure Boot + TPM unlock, one step per run
```

## What every machine does (modules/hub-fleet.nix)

- A failed unit or a failing disk shows on status.desu.re and in its journal;
  nothing is pushed anywhere.
- Its journal goes to desu (systemd-journal-upload), so `hub logs` works for
  a machine that is off or broken.
- Prometheus on desu scrapes its node and smartctl exporters: graphs and
  disk health on status.desu.re.
- desu, the worker, the desktop and the laptop (plugged in) run sccache-dist
  build servers; `hub build` wakes the worker and a switched-off desktop. The
  scheduler is on desu. Builders run at the lowest priority
  (SCHED_IDLE, nice 19, idle IO): they only get what nothing else wants.
- Nix builds go to whichever machines have room (modules/hub-builder.nix):
  desu, the desktop and the worker build for each other, weighed by what
  each has free (One build over every machine, below).
- atuin syncs the shell history through desu (Ctrl-R).
- Every machine's SSH host key is pinned in /etc/ssh/ssh_known_hosts
  (keys/hosts/NODE.pub, for Tailscale SSH and the builders' port 2222), so a
  stale line in ~/.ssh/known_hosts no longer fails with "REMOTE HOST
  IDENTIFICATION HAS CHANGED". A machine that gets a new host key needs its
  file in keys/hosts updated (`ssh-keyscan -t ed25519 NODE`).

Secrets come from `sudo hub-setup` on desu
(modules/hub-setup.nix) and reach the other machines with `hub join`.

## Sleep and wake

On the worker, `hub idle` runs every 5 minutes (`modules/hub-worker.nix`) and
suspends the machine after 30 minutes with no Nix build, nobody
logged in and a load under 0.8. desu wakes it with a magic packet to its MAC
(`modules/hub-nodes.nix`); the BIOS must have Wake-on-LAN enabled, and
`desu.hubWorker.wakeInterface` turns it on in Linux.

Active mutation jobs, scans and prebuilds reset the idle clock, even during
network waits. A signed push to desu or its daily 02:00 timer wakes worker.
The worker checks main every 15 minutes while awake, builds desktop and laptop
toplevels locally (one derivation at a time, two cores), and pushes the closures
to private Attic. It records each host's revision only after a successful push.
Nothing is switched by the prebuild. Use `journalctl -u nix-prebuild` on worker.

Worker needs the root-only GitHub App files `triage-app-id` and
`triage-app-key.pem` in `/var/lib/secrets` for scheduling and private flake
inputs, plus `attic-push.token` scoped to pull/push on `workstations`.
Keep these out of the store and the user-readable handoff. The mutation
executor uses the local Claude login. On a replacement, stop the old scheduler
and executor before copying history.sqlite, mutants.sqlite and reports with
their respective service ownership. Leave deploy.json on desu.
See [mutation testing](triage.md#automatic-mutation-testing-on-worker).

## Adding the worker

1. Build the installer and write it to a USB stick:
   `nix build .#installer-iso`, then
   `sudo dd if=result/iso/*.iso of=/dev/sdX bs=4M status=progress oflag=sync`.
2. Boot the worker from it (UEFI if the board has it). It comes up on the LAN
   with root SSH open to the desktop's key (`keys/desktop.pub`).
3. Claude finds it on the LAN from the desktop, reads its hardware, and fills
   in `hosts/worker` (disk, NIC, MAC, CPU), the spare disks and the CI share.
4. The install runs from the desktop as root (it copies the password hash
   from the desktop's `/var/lib/secrets`):
   `nixos-anywhere --flake .#worker --generate-hardware-config nixos-generate-config hosts/worker/hardware-configuration.nix root@IP`.
5. On the worker: `sudo tailscale up --ssh`, then `gh auth login` and `claude`
   as desu, and `hub join`. OpenSSH stays for Nix builds (port 2222, one key;
   modules/hub-builder.nix); port 22 can leave the LAN once Tailscale SSH works.

## One build over every machine

Every machine runs `hub capacity daemon` (modules/hub-builder.nix). Every
5 s it measures the CPU threads it has free for builds, under its ceiling
(`modules/hub-nodes.nix`: desu lets the fleet's builds fill 80% of its
12 threads, the others all of theirs), and reports them to hub serve on
desu every 15 s. `hub capacity` shows the board; Prometheus on desu has the
history (`hub_build_free_threads`, in Grafana's Explore).

It measures twice, because the two kinds of build have different places in
line:

- **Nix builds come first.** They run at normal priority, so idle-priority
  work (sccache-dist compiles) gives way to them and
  counts as free. Everything else counts as busy: services, CI, games, and
  other Nix builds.
- **sccache-dist compiles take what nothing else wants** (SCHED_IDLE, nice
  19). Everything counts as busy for them except themselves: the scheduler
  already counts the jobs it gave out.

Load that takes room away counts within seconds; room comes back over about
a minute, so a build never lands on a machine that just got busy.

**Nix:** each machine rewrites `/run/hub-capacity/nix-machines`, its builders
file, every 30 s. A builder gets one job slot per 4 free threads and a speed
factor of free threads × its `speed` (compile throughput per thread, measured:
desktop 1.0, desu 0.78, worker about 0.3). Nix gives a build to the builder
with a free slot and the least load per speed, so the work splits in
proportion to what each can give; with no free slot anywhere it builds
locally. `big-parallel` builds (compilers, kernels, browsers) leave a machine
only for a builder that can give at least half of what it has, so the
desktop keeps its own big builds while desu takes its small ones. A builder
with less than one thread free drops out until it has room. The worker is
listed only on the laptop (`desu.hubBuilder.wakeSleepers`), which wakes it;
elsewhere it is used only while it is awake anyway. The file is read when a
`nix build` starts, so a running build keeps the builders it started with.

Builders answer on OpenSSH port 2222, tailnet only, for the `nix-ssh` user
and the store protocol alone, with the key `hub join` hands out. On desu
the Nix daemon and the sccache-dist server share hub-builds.slice, whose CPU
quota (960%) holds them to the 80% however busy the fleet gets.

**sccache-dist (`hub build`):** cargo runs with sccache-dist; the scheduler on
desu hands each crate's compile to the build server with the lowest jobs per
CPU, and links locally. Each server offers the CPUs `hub capacity` finds free
for it, again at every heartbeat (every 10 s; patches/sccache-dist-live-cpus.patch),
and 0 when it has none, so compiles go where there is room. Sleeping servers
are woken.
