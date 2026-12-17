# Deploying

The servers (`desu`, `worker`) deploy themselves from Git. The workstations are
still switched by hand (`nh os switch`).

```
push to main ─► GitHub Actions `check`: evaluation gates + the VM boot test (tests/services.nix)
                   │ success
                   ▼
desmonika-deploy (desu) fast-forwards the `deploy` branch to that commit
                   │
                   ▼
comin on desu and worker fetches `deploy`, builds its own nixosConfiguration, switches
```

Setup lives in `modules/deploy.nix`; the gate itself is `desmonika deploy` in
github.com/blockgameentity/desmonika (`src/deploy.rs`).

## The gate

- Only the head of `main` is considered. A newer push supersedes a pending or failed
  one (`check.yml` cancels the older run anyway).
- `deploy` only moves forward (`force: false`). If `main` was rewritten, the gate
  refuses and logs it; move `deploy` by hand if that was intended.
- It runs when any CI job of this repository finishes (the Desmonika webhook touches
  `/run/ci-webhook/<sha256 of the repo name>`), and every 10 minutes as a fallback.
- `journalctl -u desmonika-deploy` says what it decided; it only logs changes.

Recommended on GitHub: a ruleset on `deploy` that allows only the Desmonika App to
update it, so nobody pushes there by accident.

## comin

- `comin status` on a server shows the fetched and deployed commit.
- `testing-desu` / `testing-worker`: push a branch that contains the current `deploy`
  commit plus your change. comin activates it with `switch-to-configuration test`:
  live now, gone after a reboot. Delete the branch afterwards.
- Failures show on status.desu.re ("Deployments") and in `journalctl -u comin`.
- Private inputs: on desu, `desmonika-nix-tokens` writes read-only GitHub App tokens
  (1 h lifetime, refreshed every 30 min) to `/run/desmonika-nix/nix.conf`, which comin's
  Nix reads through `NIX_USER_CONF_FILES`. The worker has no tokens; its configuration
  uses no private inputs today.

## deploy-rs (manual)

```
deploy -s .#desu                  # build here, copy, activate
deploy -s --dry-activate .#desu   # copy and show what would change
deploy -s .#worker                # wake it first: hub wake worker
```

`-s` skips deploy-rs's own `nix flake check`, which would build every check (the VM
test, ame frames, ...) first; CI has run them.

Magic rollback: the new system must confirm over a new SSH connection within 30 s, or
it reverts. Use it to try a change before committing it. comin leaves it alone until
`deploy` moves next, and then replaces it with that commit.
