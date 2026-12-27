# Disposable runners — implementation

## On-demand startup on desu

With `services.disposableRunners.queueCredentials` set, `ci-demand.service`
uses a systemd credential copy of the configured GitHub CLI hosts.yml. It needs
Actions read access to each repository and visibility into the organizations.
Restart ci-demand after rotating the credential. Prefer a dedicated read-only
login when available. The poller only issues GETs. No polling token enters a guest.

Once per minute it checks queued and in-progress runs, including their queued
matrix jobs. Each scan costs two requests per repository plus organization lists,
job lists and pagination. Monitor the account's API quota as coverage grows.
Only active private repositories are discovered in organizations. Explicit
repository pools retain their configured trust policy.

Each controller waits for a matching job ID in `/run/ci-demand/jobs.json`.
A per-job lock in `/run/ci-claims` prevents duplicate boots across slots.
GitHub decides which matching job actually gets the runner. A stale queue
cannot trigger a boot. A guest still online and idle after five minutes is
retired. Busy guests retain the normal lifetime limit. Without queueCredentials
the legacy always-on behavior remains.

Check `journalctl -u ci-demand` for scan errors and `journalctl -u 'ci-runner-*'`
for claims. Active controller services are normal even with zero QEMU guests.

## Linux

`modules/ci-runners.nix` creates one isolated single-job KVM controller per named
pool. `desmonika runner` obtains a JIT registration, starts a fresh qcow2 guest,
then removes its disk and registration. The host-only management token is supplied
through a systemd credential; only the short-lived JIT credential enters the guest.

A pool has exactly one `repository`, or one `organization` plus a named `runnerGroup`.
Labels are selectors, not authorization. Keep each pool's token separate.

### Trust levels

Every pool has a `trust` level, and the controller checks GitHub's settings against
it before **every** job. While they do not hold it refuses the job (fail closed) and
retries a minute later, so a setting changed on GitHub takes effect on the next job.

| `trust` | Serves | Checked before each job | Network defaults |
| --- | --- | --- | --- |
| `private` (default) | private repositories only | a repository is private; an organization's runner group does not allow public repositories | TCP 22/80/443, no limits |
| `public` | exactly one public repository | fork pull requests need approval for **all external contributors**; `GITHUB_TOKEN` defaults to **read** and cannot approve pull requests | TCP 80/443 (no SSH), 20 new connections/s (burst 100), 10 MB/s upload |

A public pool is what lets fork pull requests run here at all: nothing a stranger
pushes runs until a maintainer reads it and approves the run, the job gets no
secrets and a read-only token, and the VM is disposable, sandboxed and rate-limited.
Approve only runs you have read; an approved workflow is code you chose to execute.

```nix
pools.ren = {
  repository = "desu-renai/ren";
  trust = "public";
  # Fine-grained token for this repository only: Administration read/write
  # (runner registration and reading the two settings above).
  tokenFile = "/var/lib/secrets/ci-ren-token";
  memoryMiB = 8192;
};
```

and on GitHub, for that repository: *Settings → Actions → General → "Approval for
running fork pull request workflows from contributors" → Require approval for all
external contributors*, and *Workflow permissions → Read repository contents*, with
*Allow GitHub Actions to create and approve pull requests* off. Workflows on a public
pool must not use `pull_request_target` or `workflow_run` with the fork's code: those
run with the base repository's secrets and write token, and approval does not apply.

### Guest isolation

QEMU runs with `-nodefaults` (only the virtio disk and NIC exist) and its seccomp
`-sandbox` (no exec, fork, privilege changes or obsolete syscalls, as libvirt
configures it). The controller's service has no capabilities, a CPU quota of the
guest's vCPUs plus half a core, and the usual systemd protections.

Organization tokens need organization **Administration: write**. Repository tokens
need repository **Administration: write**. Both are broad credentials; rotate them
and never put their values in Nix, Git, or workflow logs.

```nix
services.disposableRunners = {
  pools = {
    private-org = {
      organization = "example";
      runnerGroup = "Self-hosted CI";
      tokenFile = "/var/lib/secrets/ci-example-token";
    };
    private-repo = {
      repository = "owner/private";
      tokenFile = "/var/lib/secrets/ci-private-repo-token";
    };
  };
  blockedIPv4File = "/var/lib/secrets/ci-blocked-ipv4";
};
```

Each pool defaults to one VM with 4 CPUs, 12 GiB RAM, an 80 GiB virtual disk, and a
one-hour TTL. Increase a pool's resources only after checking host capacity. Workflows
select its `ci-POOL-x64` label in addition to `self-hosted`, `Linux`, and `X64`.
All configured pools run concurrently.

The host denies guest-to-host, guest-to-guest, private/metadata, IPv6, and configured
origin traffic. Only public HTTP(S), the pool's `allowedTcpPorts`, and the two configured
public DNS servers are allowed. A public proxy can bypass origin-IP blocking; this is
not an application egress filter. The network service fails closed if the origin file
is missing or empty.

### Testing

```sh
nix build .#checks.x86_64-linux.runner-tests        # controller, incl. admission
# The generated rules, with real packets, in throwaway namespaces (no root needed):
unshare --user --map-root-user --net env CI_FIREWALL_RULES=RULES python3 ci/test_firewall.py
unshare --user --map-root-user --net --mount env CI_FIREWALL_RULES=RULES \
  CI_POOL=N CI_TRUST=private|public python3 ci/test_firewall_traffic.py
```

`RULES` is the `ci-firewall.nft` that `ci-network.service`'s start script loads; `N`
is the pool's position in alphabetical order of pool names.

## Mac

`darwinConfigurations.ci-mac` (`services.disposableMacRunner`, `desmonika tart`) gives each
job its own Tart VM: an APFS clone of a digest-pinned Cirrus Labs macOS image, booted
headless and deleted with its registration afterwards, so nothing a job does outlives
it. The guest is networked through Softnet, which lets it reach only globally routable
addresses (not the host, the LAN or the tailnet) minus the blocked origin IPs, and it
gets the runner tarball through a read-only share and its JIT credential over stdin.
Tart and Softnet are FSL-1.1-ALv2; Softnet needs macOS 26 and runs setuid root (a copy
outside the store, executable by `staff` only).

The pool is private, enforced the same way as on Linux: before each job the controller
refuses unless the repository is private. Public repositories (ren) run their macOS
jobs on GitHub-hosted runners, which are free for public repositories and isolated by
GitHub. Apple's licence allows macOS guests only on Apple hardware, two at a time; the
controller runs one. The first job pulls the image (tens of GB); later ones clone it.

### macOS on desu

A pool with `guest = "macos"` runs macOS on desu itself, in QEMU/KVM: each job boots a
clone of a golden x86-64 macOS image and gets its address, JIT credential and runner
on a job disk of its own, behind the same tap and nftables isolation as the Linux
guests. It serves public repositories with the same admission checks as a public
Linux pool (`lectica-macos`). It builds only; there is no GPU. Building and updating
the image: [docs/macos-ci.md](../docs/macos-ci.md).

## Desmonika webhook on desu

GitHub sends JSON workflow_job events to https://ci.desu.re/webhook through
Cloudflare and Caddy. The loopback-only ci-webhook service verifies the raw
body against X-Hub-Signature-256 using /var/lib/secrets/ci-webhook. Rotate
the secret in GitHub and on the host together, then restart ci-webhook.
The receiver has no GitHub API token, App key or VM privileges.

A verified queued, in_progress or completed delivery updates a hashed
repository marker in /run/ci-webhook. The queue reader prioritizes a fresh
GitHub query for that repository only if it is in its own inventory. Payloads
cannot supply runner commands, job IDs or credentials to a VM. The normal
one-minute scan covers missed deliveries and repositories without an approved
App installation. Check both services with journalctl -u ci-webhook -u ci-demand.

## Restore points

With `services.disposableRunners.snapshots`, ci-snapshots.service boots one
network-isolated template per distinct image and machine configuration.
It saves the stopped guest before registration, restores a temporary copy and
requires a guest acknowledgement. The macOS probe also compiles Intel and
arm64 binaries, checks the arm64 architecture and runs the Intel binary.
Only passing templates are published under /var/lib/ci-snapshots.

Each job uses a new disk overlay, VM generation ID, clock update, random seed
and one-time registration. The controller still checks admission before
restore. Missing or broken templates fall back to a normal boot. The timer
checks every 15 minutes. Image, kernel, QEMU or bootstrap changes invalidate
old templates. A template occupies disk space while idle, with no live QEMU.
Inspect `journalctl -u ci-snapshots` and the runner journal for fallback messages.
A probe measures the handoff, not GitHub runner registration time.

Default-branch push events wake the separate [mutation scheduler](../docs/triage.md).

## Host capacity

Set `extraSlots` on a pool to let it use idle capacity. Each extra controller
inherits the original labels, repository or organization, runner group, token,
trust checks, firewall and guest limits. It gets a separate TAP and disk.
Controllers share job locks and boot only for matching demand. Replicas add
no repository polling. They are appended after the base controllers so that
adding a replica leaves the base addresses unchanged.

All QEMU runners and snapshot builders run inside `ci-runners.slice`, and
disposable Linux/Windows virtio overlay disks (`disk.qcow2`) use
`cache=unsafe,discard=unmap` since every guest disk is deleted when its job
exits (macOS keeps default caching because its AHCI snapshot path hits an
`ahci_commit_buf` segfault in QEMU 10.2 with `cache=unsafe`). The Linux guest image
(`ci/guest.nix`) enables zstd `zramSwap` (50% of RAM), higher Docker pull/push
concurrency (10), and pre-bakes `sccache`, `mold`, `lld`, `cargo-nextest`,
`pkg-config`, `cmake`, `ninja`, and `zstd` so jobs skip downloading them.

On `desu`, all on-demand guests share 20 vCPUs and 36 GiB. Standard Linux pools
use 6 GiB RAM (backed by guest zstd zramSwap) and `x-icebreak` uses 8 GiB, while
macOS and Windows pools stay at 8 GiB. Each reserves its configured RAM plus
1 GiB for QEMU, rounded up to 256 MiB. The waiting job of the pool with the
lowest `priority` (ExamWatcher), and the oldest among equals, takes both
reservations under the admission lock or releases both. Process exit releases
the locks. Up to five 6 GiB Linux guests fit concurrently alongside snapshots
and production services.

On `desktop` (i7-14700K, 32 GiB RAM), Linux pools also run as VR-aware burst
runners (`cpuBudget = 16`, `memoryBudgetMiB = 18432`, 8 vCPU / 8 GiB per guest,
two concurrent VMs). `desktop`'s `ci-demand.service` mirrors `desu`'s
`/run/ci-demand/jobs.json` over Tailscale (`serveQueuePort = 9277` on `desu`,
`queueMirror` on `desktop`) every 10 s instead of polling GitHub directly —
avoiding GitHub's 5,000 req/hr rate limit and inheriting `desu`'s webhook
responsiveness with zero extra API calls. `services.disposableRunners.optionalSecrets = true`
guards the units with `ConditionPathExists` until `/var/lib/secrets/ci-blocked-ipv4`
and `/var/lib/secrets/ci-*-token` are copied from `desu` (`0600 root:root`).
When VR starts, `modules/vr-performance.nix` stops `ci-demand.service` so no
new VMs boot and confines any running `ci-runners.slice` VMs to E-cores and a
cgroup memory cap, restarting `ci-demand.service` when VR exits.

The budget is static and excludes production services and snapshot creation.
Drain running guests before switching the network or controller generation.
Check the new TAPs and guest claims before increasing capacity further.

## Shared Actions workflows

The templates live here and are copied into the calling repository. This lets
repositories with a local-only Actions policy use the exact revision under
review. Each repository owns its triggers, cancellation, runner labels and
project-specific composite action. From this directory run

```sh
python3 sync-checks.py --check ~/proj/Bloody ~/proj/icebreak
python3 sync-checks.py --nightly --check ~/proj/lectica ~/proj/renai/renai
```

Omit `--check` to update the shared files. Review and land them together with
their callers. Check required status names before enabling the new calls.
Changes must reach the nightly branch before a nightly push can use them.

* Rust checks use a verified sccache binary and GitHub's repository-scoped
  backend. Main pushes populate the cache. PRs and dispatches use read-only
  mode. An unavailable cache leaves the original Cargo command in place.
  No shared writable host directory or long-lived cache credential enters a VM.
* The nightly publisher accepts successful build results from the same run.
  Only the publish job needs contents write. Lectica allows partial releases,
  manual dispatch and retention of 14 builds. Its Linux-hosted nightly builds
  use a separate compiler cache namespace. Renai requires the aggregate gate,
  retains every nightly commit and publishes platform evidence. Its Podman CI
  mounts the restored Cargo target directory. Its release legs remain separate.
* Icebreak creates a draft before uploads and publishes after smoke checks.
  Its release path stays independent. Bloody has Windows and portable checks
  and no release trigger.
