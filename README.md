# desu.re

This flake builds my servers, workstations, and disposable GitHub Actions runners. Two machines stay on. **`desu`** serves the public sites, coordinates builds, and runs CI guests. **`worker`** prebuilds workstation updates, runs mutation tests, and checks whether the server and its backups are healthy.

The same checkout also defines my Wayfire desktops, a Windows environment managed through WSL, and two nix-darwin configurations. [`flake.lock`](flake.lock) records exactly which versions go into a build.

[System map](#system-map) · [Machines](#machines) · [Making a change](#making-a-change) · [Services](#services) · [CI](#ci) · [Storage and recovery](#storage-and-recovery) · [Operations](#operations)

## System map

Follow a push from GitHub to the servers, a request from Cloudflare to an application, or a build from a workstation to the cache. Solid arrows show the main paths. Dotted arrows show supporting connections and optional paths. The map describes the configuration in Git. Use `hub deploy status` to see which revision each server runs.

```mermaid
flowchart TB
  subgraph source["01 · Source and deployment"]
    direction LR
    inputs["flake.lock"] --> repo["nixos-config · main"]
    updates["Weekly update PRs"] --> repo
    repo --> checks["Actions · check"]
    checks --> tests["Eval, build, boot VM"]
    tests -->|green head| gate["Desmonika gate"]
    gate -->|fast-forward| deploy["deploy branch"]
  end

  subgraph fleet["02 · Always-on fleet"]
    direction LR
    comin["Comin on each server"] --> hubhost["desu · stable"]
    comin --> helper["worker · stable"]
    hubhost --> hub["hub · jobs and capacity"]
    hubhost --> web["Caddy and applications"]
    hubhost --> runners["Disposable runner host"]
    helper --> prep["Nix prebuilds"]
    helper --> mutants["Mutation tests"]
    helper --> probes["Independent health checks"]
    hub <-->|Tailscale SSH| helper
  end

  subgraph clients["03 · Workstations and personal environments"]
    direction LR
    profiles["Home Manager and palette"] --> linux["NixOS unstable"]
    linux --> desk["desktop · NVIDIA"]
    linux --> lap["laptop · hibernation"]
    desk --> way["Wayfire and Ironbar"]
    lap --> way
    way --> ame["ame wallpaper"]
    profiles --> wsl["NixOS-WSL"]
    wsl -->|copy settings| win["Windows apps"]
    profiles --> mac["MacBook Air · nix-darwin"]
    mac --> brew["Homebrew casks"]
    usb["Installer ISO"] -.->|SSH bootstrap| install["nixos-anywhere and disko"]
  end

  subgraph builds["04 · Shared builds and caches"]
    direction LR
    dev["Rust projects"] --> dist["sccache-dist scheduler"]
    dist --> builders["Available fleet builders"]
    shells["Project shells and packages"] --> attic["Attic on desu"]
    generations["Workstation prebuilds"] --> attic
    attic --> pub["desu · public cache"]
    attic --> priv["workstations · private cache"]
    pub --> guests["Disposable Linux guests"]
    pub --> nix["Nix clients"]
    priv -->|Tailscale| nix
  end

  subgraph ci["05 · GitHub Actions on desu"]
    direction LR
    events["GitHub events"] --> hook["ci.desu.re/webhook"]
    hook --> demand["ci-demand"]
    api["Actions API"] -->|reconcile| demand
    demand --> match["Match runner pool"]
    match --> claim["Job lock"]
    claim --> budget["18 vCPUs · 36 GiB"]
    budget --> jit["Trust check and JIT"]
  end

  subgraph jobs["06 · One job per guest"]
    direction LR
    kvm["QEMU and KVM"] --> nixvm["NixOS image or snapshot"]
    kvm --> apple["macOS x86-64 clone"]
    nixvm --> tools["Nix, Docker or Podman"]
    apple --> xcode["Xcode and Apple SDKs"]
    tools --> finish["Discard disk and registration"]
    xcode --> finish
    kvm -.-> firewall["Per-TAP nftables isolation"]
    arm["Optional Apple Silicon host"] -.-> tart["Private Tart guest"]
    rust["Rust checks"] --> gha["Repository Actions cache"]
    releases["Nightly branch"] --> assets["Project release artifacts"]
  end

  subgraph publicweb["07 · Public ingress"]
    direction LR
    browser["Web clients"] --> cf["Cloudflare"]
    cf -->|HTTPS| edge["Caddy on desu"]
    edge --> chat["chat · Fluxer"]
    edge --> tex["overleaf · editor"]
    edge --> lyrics["ttml · API and worker"]
    voice["Voice clients"] -->|direct media| live["LiveKit"]
    live --> chat
    discord["Discord"] <--> bridge["Bifröst"]
    bridge <--> chat
    tex --> mongo["MongoDB and Redis"]
  end

  subgraph platform["08 · Identity, hosting and automation"]
    direction LR
    sites["Caddy virtual hosts"] --> auth["auth · Authentik"]
    auth -->|OIDC| files["i · Zipline"]
    auth -->|login| dashboard["status · Grafana"]
    sites --> vault["vault · Vaultwarden"]
    tor["Tor onion service"] --> forge["Forgejo and LFS"]
    forge --> registry["Container registry"]
    registry --> images["TTML and SPAR"]
    sites --> binary["nix · public Attic endpoint"]
    reseed["Cheesetool reseed"] --> operator["Loopback operator API"]
    issues["GitHub issues and PRs"] --> triage["Desmonika triage"]
    triage --> models["Local llama.cpp models"]
  end

  subgraph storage["09 · Data and recovery"]
    direction LR
    state["NVMe state"] --> snap["Btrfs snapshots"]
    db["PostgreSQL and Vaultwarden"] --> dumps["Consistent database dumps"]
    snap --> restic["Encrypted restic"]
    dumps --> restic
    workerdata["Worker export"] --> restic
    restic --> repo["/srv/restic/desu · encrypted HDD pool"]
    disks["Local disks"] --> bulk["/srv/bulk · mergerfs"]
    bulk -->|NFS over Tailscale| consumers["Workstations"]
    bulk -.->|cold files| crypt["rclone crypt"]
    crypt --> drive["Google Drive"]
    uploads["Zipline uploads"] --> zipvol["/srv/zipline · Btrfs"]
    restic --> drill["Weekly restore drill"]
  end

  subgraph health["10 · Observability"]
    direction LR
    nodes["Node and SMART exporters"] --> prometheus["Prometheus"]
    blackbox["Public and loopback probes"] --> prometheus
    prometheus --> grafana["Grafana dashboards"]
    journals["Fleet journals"] --> logs["Journal collector on desu"]
    logs --> tail["hub logs"]
    independent["Worker monitor"] --> freshness["DNS, sites and backup freshness"]
  end

  source -->|pull and switch| fleet
  fleet <-->|hub over Tailscale| clients
  clients -->|request builds| builds
  builds -.->|public substitutes for Linux| ci
  ci -->|start a single-use VM| jobs
  jobs ~~~ publicweb
  publicweb -->|Caddy routes| platform
  platform -->|persistent data| storage
  storage -.->|backup health| health

  style source fill:#eff6ff,stroke:#7796bb,color:#193450
  style fleet fill:#eff6ff,stroke:#7796bb,color:#193450
  style clients fill:#eff6ff,stroke:#7796bb,color:#193450
  style builds fill:#edf8f4,stroke:#69a793,color:#133d34
  style ci fill:#f6f1fc,stroke:#ad93c8,color:#432858
  style jobs fill:#f6f1fc,stroke:#ad93c8,color:#432858
  style publicweb fill:#fff6e8,stroke:#c49b58,color:#513315
  style platform fill:#fff6e8,stroke:#c49b58,color:#513315
  style storage fill:#edf8f4,stroke:#69a793,color:#133d34
  style health fill:#edf8f4,stroke:#69a793,color:#133d34
  classDef default fill:#ffffff,stroke:#738196,color:#172a40
  classDef host fill:#1e3a5f,stroke:#7caee5,color:#fff
  classDef data fill:#154b43,stroke:#69b9a2,color:#fff
  classDef control fill:#503363,stroke:#c49bdf,color:#fff
  class hubhost,helper,desk,lap,mac,wsl,kvm,arm host
  class attic,priv,pub,gha,bulk,zipvol,drive,restic,mongo,prometheus data
  class checks,gate,comin,claim,budget,jit,firewall,auth,drill control
```

## Machines

The [fleet inventory](modules/hub-nodes.nix) contains four Linux machines. The [flake](flake.nix) also exposes build targets for other operating systems and installation media.

| Target | What it builds | How it changes |
| --- | --- | --- |
| [`desu`](hosts/desu/configuration.nix) | Stable NixOS server, public edge, storage, CI, monitoring, and build coordination | Comin follows `deploy` |
| [`worker`](hosts/worker/configuration.nix) | Stable NixOS builder, mutation worker, and independent monitor | Comin follows `deploy` |
| [`desktop`](hosts/desktop/configuration.nix) | Wayfire workstation, Windows dual boot, GPU workloads, and spare build capacity | `nh os switch` |
| [`laptop`](hosts/laptop/configuration.nix) | Wayfire workstation with encrypted storage and hibernation | `nh os switch` |
| [`wsl`](hosts/wsl/configuration.nix) | Terminal environment on Windows. Home Manager copies native app settings through `/mnt/c` | [Windows instructions](docs/windows.md) |
| [`macbook`](hosts/macbook/configuration.nix) | Apple Silicon workstation with shared shell tools and Homebrew GUI apps | [Mac bootstrap](docs/macos.md) |
| [`ci-mac`](hosts/mac/configuration.nix) | Separate nix-darwin target with an opt-in Tart runner for private repositories | Enable the runner explicitly |
| [`ci-guest`](ci/guest.nix) | Linux guest image for the disposable runners | `nix build .#ci-guest` |
| [`installer`](hosts/installer.nix) | Bootable ISO accepting the desktop's SSH key for root access | `nix build .#installer-iso` |

The desktop runs a Valve Index through [Monado](docs/vr.md). The Linux workstations share [Wayfire](docs/wayfire.md), [ame](docs/ame.md), and the [Rust development environment](docs/rust-development.md). Start with [`palette.nix`](palette.nix) for colors, [`home/`](home/) for user preferences, and [`modules/`](modules/) for system services. Machine-specific choices belong in [`hosts/`](hosts/).

## Making a change

This is a public repository with private dependencies. A full evaluation needs read access to the private GitHub inputs and their private Git dependencies. Configure credentials outside the checkout. Keep tokens, runtime data, and the server's origin address out of Git and the Nix store. See [secret handling](docs/secrets.md).

From the repository root, start with the narrowest check for the change.

```sh
# Check the public tree and evaluate the flake without building every output.
nix run nixpkgs#python3 -- scripts/check-public-secrets.py
nix flake check --no-build

# Build one machine without activating it.
nix build --no-link .#nixosConfigurations.desktop.config.system.build.toplevel

# Exercise the controller or boot the public services in a test VM.
nix build -L --no-link .#checks.x86_64-linux.desmonika-tests
nix build -L --no-link .#checks.x86_64-linux.services
```

The [VM test](tests/services.nix) needs KVM. Add new source files to Git before evaluating a Git-backed flake. On a workstation, run `nh os test` to try a generation and `nh os switch` to make it persistent. Run both as your normal user.

For servers, push to `main`. The [check workflow](.github/workflows/check.yml) scans the tree, evaluates configurations, runs targeted builds, boots the service VM, and evaluates both Darwin targets. Desmonika promotes only a successful current head to `deploy`. Each server then builds and switches independently. If a change appears on GitHub but the machine still runs the old configuration, check the [deployment gate](docs/deploy.md) before rebuilding manually.

## Services

Web traffic reaches Caddy through Cloudflare. The [edge firewall](modules/edge.nix) restricts HTTP and HTTPS to Cloudflare source ranges. Fluxer voice takes a separate path over TCP 7881 and UDP 7882. Administration uses Tailscale SSH.

| Public name | Owner and dependencies |
| --- | --- |
| [chat.desu.re](https://chat.desu.re) | [Fluxer](docs/fluxer.md) runs its Compose bundle. [Bifröst](docs/bifrost.md) relays linked Discord channels. |
| [overleaf.desu.re](https://overleaf.desu.re) | [Overleaf](modules/apps.nix) uses MongoDB and Redis. Read the [database upgrade notes](docs/overleaf-upgrade.md) before changing versions. |
| [ttml.desu.re](https://ttml.desu.re) | The TTML API delegates work to a separate worker. [Client access](docs/ttml-clients.md) covers tokens and CORS. |
| [auth.desu.re](https://auth.desu.re) and [i.desu.re](https://i.desu.re) | [Authentik and Zipline](docs/file-hosting.md) handle identity and uploads. |
| Tor only, no public name | [Forgejo](modules/forgejo.nix) serves Git, LFS, and the private container registry used by TTML and SPAR. |
| [vault.desu.re](https://vault.desu.re) | [Vaultwarden](modules/vaultwarden.nix) serves Bitwarden clients. Its admin page stays private. |
| [nix.desu.re/desu](https://nix.desu.re/desu) | [Attic](modules/nix-cache.nix) serves public substitutes. The private `workstations` cache is reachable over the tailnet. |
| [status.desu.re](https://status.desu.re) | [Grafana](modules/monitoring.nix) displays Prometheus data behind Authentik. |
| `ci.desu.re/webhook` | The [webhook receiver](hosts/desu/local.nix) accepts GitHub events. Other paths return 404. |

The SPAR bot and [cheesetool reseed node](docs/cheesetool-reseed.md) run without public web frontends. [Issue triage](docs/triage.md) runs local models on `desu`. Mutation testing runs on `worker`.

## CI

There are three different ways this fleet reuses build work.

| Workload | What gets reused | Boundary |
| --- | --- | --- |
| Nix builds | Signed store paths in Attic, including [prebuilt generations](modules/nix-prebuild.nix) and [project shells](modules/nix-cache-projects.nix) | Disposable guests receive the public cache only |
| Local Rust builds | `hub build` sends compiler work to available [fleet builders](modules/hub-builder.nix) | Private fleet over Tailscale |
| GitHub Actions | [sccache](ci/shared/.github/actions/compiler-cache/start.cjs) uses GitHub's repository cache. Renai restores Cargo targets into Podman. | Main pushes populate the shared check cache. Pull requests read it. Lectica nightly builds use a separate namespace. |

### How a runner starts

1. A webhook wakes the controller. Polling reconciles the queue with GitHub.
2. A matching pool claims a job. The oldest waiting run has priority. The host reserves CPU and memory together, including 1 GiB per guest for QEMU.
3. Desmonika verifies the repository or runner-group policy and requests a single-use registration. A label selects a pool. Authorization comes from the repository and group settings.
4. The job runs inside a fresh Linux guest or an [x86-64 macOS clone](docs/macos-ci.md). The host filters each guest's network traffic. After the job, the controller removes the writable disk and registration.

The [server configuration](hosts/desu/local.nix) defines **16 base controllers and 11 extra slots**. All share **18 vCPUs · 36 GiB**. Four 8 GiB guests fit, as do three 10 GiB guests. Idle controllers consume no guest allocation. See the [runner guide](ci/README.md) for pool setup, trust checks, and workflow synchronization.

### Project workflows

Bloody and Icebreak call the same [Rust check workflow](ci/shared/.github/workflows/rust-check.yml) with project-local steps. Lectica and Renai share a [nightly publisher](ci/nightly/.github/workflows/publish-nightly.yml). The caller decides which builds must succeed and when to publish.

| Project | Release behavior |
| --- | --- |
| Lectica | A newer nightly supersedes the older run. Successful targets can ship with missing platforms listed. Keeps 14 nightlies. |
| Renai | Branch pushes build artifacts. Each nightly commit requires the full aggregate gate and publishes platform evidence. |
| Icebreak | Its own workflow stages a draft, uploads packages, and publishes after smoke checks. |
| Bloody | Windows and portable Rust checks. No nightly release trigger. |

Shared files are copied into each repository so local-only Actions policies work and each commit contains its own workflow definitions. A change here reaches consumers after synchronization and a push to the relevant branch.

## Storage and recovery

**Start with the path that holds the data.** Rolling back a system generation changes the software. Recovering a database or a deleted upload requires the corresponding data copy.

| Data | Location and recovery path |
| --- | --- |
| Service state | [Backup jobs](modules/backup.nix) quiesce selected writers, take Btrfs snapshots, and include consistent PostgreSQL and Vaultwarden dumps. |
| Worker state | `desu` pulls a worker export over Tailscale SSH and stores it in restic. |
| Bulk files | [mergerfs](modules/bulk.nix) presents local disks and [encrypted cloud branches](modules/bulk-cloud.nix) at `/srv/bulk`. The workstations mount the same path over NFS. |
| File recovery | [Local Btrfs history and a separate encrypted Restic vault](docs/storage-recovery.md#bulk-file-recovery) protect local files. Automatic cloud moves are disabled. |
| Uploads | `/srv/zipline` is a separate Btrfs subvolume. Check upload coverage separately from database backups. |
| Backup repository | `/srv/restic/desu` holds the encrypted repository on `@restic`. It stays outside mergerfs and cloud tiering. |

The [weekly restore drill](modules/fleet-recovery.nix) checks Vaultwarden, the worker archive, and a PostgreSQL restore in an isolated cluster. Review the latest result before relying on a backup. For disk work, compare [recovery procedures](docs/storage-recovery.md) with the [current mount configuration](hosts/desu/local.nix). Older storage plans describe different hardware.

## Operations

Run these from a configured machine with [hub](docs/hub.md). Commands that need central state are forwarded to `desu`.

```sh
hub nodes                       # Reachability and machine roles
hub health                      # Service and backup health
hub capacity                    # Available build resources
hub jobs                        # Background work
hub cache stats                 # Cache usage
hub deploy status               # Compare deployed revisions
hub logs desu -f -u ci-demand   # Follow runner discovery
```

| If you need to… | Start here |
| --- | --- |
| Add a machine | [Host layout](hosts/README.md), [worker bootstrap](docs/hub.md), [installer source](hosts/installer.nix) |
| Change a pinned dependency | [Weekly update workflow](.github/workflows/update.yml) and [flake inputs](flake.nix) |
| Diagnose a queued job | [Runner logs and claims](ci/README.md), [controller configuration](modules/ci-runners.nix) |
| Investigate a failed rollout | [Deployment and rollback](docs/deploy.md), [server activation](modules/deploy.nix) |
| Recover the original installation instructions | [Archived partitioning, migration, and acceptance notes](https://github.com/blockgameentity/nixos-config/blob/e47728a3293996051af4d708b6cbbf6315dff47a/README.md#installing-a-machine). Check device names and current hardware definitions before using historical commands. |
