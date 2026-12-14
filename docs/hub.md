# hub: the machines as one system

[hub](https://github.com/blockgameentity/hub) is one command on every
machine. It knows them all (`modules/hub-nodes.nix`) and which one it is
running on (`home/hub.nix` writes `$HUB_CONFIG`). Commands that need the
hub's state (the queue, waking machines) run on desu; from anywhere else they
are forwarded over Tailscale SSH.

| Machine | Role | |
| --- | --- | --- |
| desu | hub | Always on. Keeps the queue (pueue); the services, CI, the cache. |
| worker | worker | The old DDR3 box. Runs queue jobs; asleep when there are none. |
| desktop, laptop | client | Forward to the hub. |

```
hub nodes              # who is up, asleep or off, and what each is running
hub queue status       # = mutq status, per node
mutq add OWNER/REPO    # = hub queue add; --on worker pins it there
hub wake worker        # Wake-on-LAN from desu, then wait until it answers
hub wake desktop       # the desktop too (enp3s0; BIOS wake-from-LAN on)
hub deploy [NODE]      # build the pushed commit there, switch, roll back if it drops off the tailnet
hub deploy desu --rollback
hub build -- --release # cargo build with every machine's cores (sccache-dist)
hub logs laptop -f -u attic-upload   # any machine's journal, kept on desu
hub clip copy / paste  # one clipboard for all machines (Super+Alt+C / V)
hub send FILE --to laptop            # Taildrop; without --to: a link on i.desu.re
hub notify "done"      # a push to the phone (ntfy.desu.re, topic hub)
hub join               # once per machine: its secrets from desu
hub trusted-boot       # Secure Boot + TPM unlock, one step per run
```

## What every machine does (modules/hub-fleet.nix)

- A failed system unit is pushed to ntfy (topic `alerts`) with its last log
  lines, at most once per unit per half hour; so is a failing disk (smartd).
- Its journal goes to desu (systemd-journal-upload), so `hub logs` works for
  a machine that is off or broken.
- Prometheus on desu scrapes its node exporter: grafana.desu.re.
- Its disks report to Scrutiny on desu: scrutiny.desu.re.
- desu, the worker, the desktop and the laptop (plugged in) run sccache-dist
  build servers; `hub build` wakes the worker and a switched-off desktop. The
  scheduler is on desu. Builders, like mutq jobs, run at the lowest priority
  (SCHED_IDLE, nice 19, idle IO): they only get what nothing else wants.
- The worker builds Nix derivations for the laptop (modules/hub-builder.nix),
  woken through hub serve; elsewhere `--builders @/etc/nix/hub-machines`.
- atuin syncs the shell history through desu (Ctrl-R).

Machines never hold the ntfy token: they post to `hub serve` on desu
(tailnet port 7480), which adds it. Secrets come from `sudo hub-setup` on desu
(modules/hub-setup.nix) and reach the other machines with `hub join`.

## The queue across machines

pueue on desu has one group per machine that runs jobs: `mutq` (desu) and
`mutq-worker`. New jobs go into desu's. Every 3 minutes `hub queue balance`
(a user timer on desu) gives each machine with a free slot and an empty line
one job from the back of the busiest line. A sleeping worker is woken first
and only served once it answers. A job in the worker's group runs there over
SSH; its output streams into pueue on desu, so `log` and `follow` work as
usual. If the worker never answers, the job goes back into desu's line.

## Sleep and wake

On the worker, `hub idle` runs every 5 minutes (`modules/hub-worker.nix`) and
suspends the machine after 30 minutes with no queue job, no Nix build, nobody
logged in and a load under 0.8. desu wakes it with a magic packet to its MAC
(`modules/hub-nodes.nix`); the BIOS must have Wake-on-LAN enabled, and
`desu.hubWorker.wakeInterface` turns it on in Linux.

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

## One compile over every machine

`hub build` runs cargo with sccache-dist: the scheduler on desu hands each
crate's compile to a free build server (desu, the worker, the desktop) with
the toolchain it needs, and links locally. Sleeping servers are woken. Nix's
distributed builds spread whole derivations instead: the worker takes the
laptop's (modules/hub-builder.nix), the Mac builds for macOS.
