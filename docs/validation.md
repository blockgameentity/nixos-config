# Infrastructure implementation and validation

## Branch and scope

Work is on `infra/infrastructure-overhaul`, in separate commits. Nothing was deployed, no physical
disk was changed, no production OAuth/Drive account was contacted and no main branch was merged or
force-pushed. The pre-existing Mission Center `pkexec` wrapper fix is included separately.

| Commit | Implementation |
| --- | --- |
| `4f057a7` | Stable Rust profile, requested Cargo extensions, Fenix shells and pinned Nextest |
| `4dea37a` | Restic optional/disabled; no mandatory credentials, timers or recurring backup |
| `d8c4af9` | Disabled LUKS2/Btrfs RAID1 mount foundation, read-only inventory/health tools and storage runbooks |
| `41001c0` | Pinned Strata 1.2.2 replaces Dolphin launcher/MIME/D-Bus/portal integration |
| `b4dd8ff`, `a5ca7fe` | Seven-case disposable NFS/WebDAV/local Cargo benchmark runner and CI |
| `daa709f` | Disabled Zipline/OxiCloud/Authentik/WebDAV/NFS configuration and Discord ID policy |
| `37e2944` | Experimental encrypted Google Drive/tiering primitives, Crane package and NFS client option |

## Checks executed successfully

- `nix build -L --no-link .#checks.x86_64-linux.config-eval`: desu, laptop and desktop evaluation.
- `hosting-eval`: synthetic two-member encrypted pool with Zipline, OxiCloud, Authentik, WebDAV
  forwarder and NFS all enabled. No real devices/services are started by this check.
- `preflight-tests` (including storage calculations/redaction), `runner-tests`, and the public-source
  secret scan. The secret scan passed after all service/tiering changes.
- `nextest-security`: executes the actual pinned `cargo-nextest 0.9.151`, outside the affected
  RUSTSEC-2026-0412 range. OSV reported no other cargo-nextest advisories during the audit.
- `storage-benchmark-tests`: seven matrix combinations, safe roots and independent cache/incremental
  environment controls. No remote performance result was measured.
- `tiered-storage-tests`: offline formatter, Clippy with warnings denied and ten Rust tests using
  mock remote storage. `cargo nextest run` and `cargo clippy --all-targets --all-features` also
  passed in the Fenix stable shell. `cargo deny check advisories licenses bans sources` passed
  with a refreshed advisory database and no ignore entries.
- `nix build .#packages.x86_64-linux.tiered-storage`: Crane cached build including `gdrive`, all
  tests and install phase. Strata, Zipline and OxiCloud application packages also built.
- `nix eval .#darwinConfigurations.ci-mac.system.drvPath`: existing macOS runner configuration.
- Stable/nightly/coverage dev-shell evaluation: fixed self-shadowing between toolchain names and
  shell output names; the stable shell executed formatting, Clippy and Nextest.

## Incomplete by design or external dependency

The tiering crate is not a production OxiCloud backend and is not installed/enabled on a host.
OxiCloud needs upstream-compatible location-aware reads and transactional reference-count/read/
GC integration before local eviction can be safe. Its worker refuses deletion; no cloud quota,
API throughput, range/resume or provider-consistency claim has been measured. The placeholder
binary exits and no migration timer exists. PostgreSQL lease/recovery behavior has not been run
against a disposable database yet, so crash-safe production integration remains incomplete.

All new hosting, RAID and NFS services default to disabled. Actual SMART/model/serial/byte inventory,
spare-drive presence and CMR/SMR status are unknown. Exact post-partition capacity is not calculated
until those facts exist. No drive migration is approved. CachyOS and desktop NVMe/USB remain excluded.
Boot failover, degraded recovery, real NFS throughput, service hardening and file/OIDC behavior
need live/disposable acceptance tests. Existing application recovery remains distinct from the new
storage plan; no recurring backup service has been added.

## External steps before production

1. Inventory hardware privately, verify controller/PSU/cooling/PCIe and drive health, preserve source
   data and explicitly approve each destructive migration step. Supply stable by-id members and
   interactive LUKS recovery material. Test boot/unlock, scrub and service mount failure.
2. Create proxied Cloudflare DNS records, verify plan request limits/cache rules, Discord OAuth,
   Authentik applications and runtime secrets. Test approved/denied/alternate enrollment, existing
   sessions, revocation and public links. Apply the Discord allowlist blueprint only after secrets.
3. Configure Tailscale ACL/serve and real NFS client hostname; test WebDAV range/resume/large files,
   anonymous shares and non-Cloudflare origin rejection. Keep NFS separate from OxiCloud blobs.
4. For cloud research, authorize only a disposable Drive namespace, verify account quota/API/scope
   and retention semantics, and provision both encryption keys plus OAuth credentials outside Git.
   Complete OxiCloud's transactional tier integration and failure-injection suite before enabling
   automatic remote eviction; it is currently off and cannot delete local objects.

See `docs/file-hosting.md`, `docs/storage-migration.md`, `docs/storage-recovery.md`,
`docs/rust-development.md`, `services/tiered-storage/README.md` and `benchmarks/storage/README.md`
for procedures. No actual benchmark or production-readiness result is inferred from evaluation.
