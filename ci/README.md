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
