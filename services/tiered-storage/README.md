# Experimental tiered storage core

## Implemented scope

This crate provides provider-neutral object operations, an optional OpenDAL 0.59.5 Google Drive
adapter, AES-256-GCM with fresh nonces and associated data, separate HMAC-SHA256 object-naming
keys, deterministic opaque names, authenticated remote verification, PostgreSQL lease/state
primitives and conservative tiering policies. Keys are zeroized on drop. `time` replaces chrono
(RUSTSEC-2026-0543); there are no advisory exceptions in `deny.toml`. The lockfile is committed
and Crane caches Nix build dependencies.

`write_verified` encrypts locally, uploads, retrieves, authenticates and compares plaintext before
success. No plaintext fallback exists. The provider sees opaque paths under one dedicated root,
never usernames or original filenames. Retain both independent 32-byte keys and the format version
in the independent vault. Losing the encryption key makes remote-only data unreadable.

## Explicit production boundary

OxiCloud 0.10.1 selects one active storage backend; `entry_backend.rs` routes uploads to it and
migration code copies between configured backends. Its `BlobStorageBackend` trait does not supply
transactional reference/read leases or a unified tier index. This crate is **not registered as an
OxiCloud backend**, no migration daemon runs, `automatic_eviction` is false, and the worker
refuses local deletion. The placeholder binary exits instead of pretending to run a service.

Before production, an upstream-compatible OxiCloud change must add location-aware reads, shared
reference-count/read leases, concurrent deletion/upload fencing, transactional registration,
recovery/reconciliation, bounded remote reads/cache accounting, GC safety and admin metrics. It
must prove retries, duplicate jobs, interrupted transfers, concurrent deletion/read/upload,
corrupt/missing objects, full local/cloud quota, revoked credentials and process/database recovery
with disposable PostgreSQL and mock remotes. Those integration guarantees are not implemented.

## Checks actually supported

```console
nix develop .#stable
cd services/tiered-storage
cargo fmt --check
cargo clippy --all-targets --all-features -- -D warnings
cargo nextest run
cargo deny check advisories licenses bans sources
cargo test --features gdrive
nix build .#packages.x86_64-linux.tiered-storage
```

Tests use mock/in-memory remotes and never contact Google Drive or production PostgreSQL. They
cover wrong keys, corrupted ciphertext, post-upload corruption, put/get outages, retries, missing
objects, local availability, cold/high/low watermark hysteresis and the local-eviction precondition.
They do not prove provider consistency, object locking, database recovery or OxiCloud integration.

## Future authorized test namespace

Create a dedicated Drive folder and test OAuth client, verify quota/account/API restrictions and
provide root/client ID/secret/refresh token only through a root-only `/var/lib/secrets` file.
Never scan personal Drive content. OpenDAL documents full Drive scope for its refresh flow;
`drive.file` behavior and server-side access need verification with the disposable application.
The initial OAuth consent is manual; OpenDAL only refreshes access tokens. Google's historical
750 GB/day Workspace guidance is account-specific and not a capacity guarantee. Measure provider
limits before enabling concurrency; no performance or quota result is asserted here.

The remote tier is not a Btrfs member, NFS export or rclone/mergerfs mount. Remote-only primary
data can become unavailable or permanently lost through account suspension, provider deletion,
revoked credentials or lost keys. This does not alter the deliberate no-restic policy. Cryptomator
CLI is omitted from the universal profile because it adds a Java runtime and duplicates rclone
crypt's optional client-side vault role; Nixpkgs' maintained 0.6.2 package can be added when vault
compatibility is required. rclone crypt covers
optional user-controlled encryption; the server-side tier is encryption relative to Google, not
zero-knowledge E2EE between users and recipients.
