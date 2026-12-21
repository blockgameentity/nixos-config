# Triage bot

A GitHub App that labels new issues and pull requests and points out likely duplicate issues.
Runs on desu (modules/triage.nix, [Desmonika](https://github.com/blockgameentity/desmonika)) with Qwen3-4B-Instruct-2507 and
Qwen3-Embedding-0.6B under llama.cpp (Vulkan) on the GTX 1060 (proprietary 580 legacy driver).

## Security

- Issue triage polls every five minutes. The separate CI webhook receives workflow_job and push events. llama servers listen on 127.0.0.1 only.
- Desmonika needs Issues and Pull requests write, Metadata and Actions read, and Contents write for mutation branches.
- Installations on owners outside `desu.triage.owners` are ignored.
- Labels only items that have none, only from the repo's labels minus `denyLabels` (globs),
  constrained by JSON schema and re-checked; at most `maxLabels`.
- Only comment: a fixed text naming the similar issue's number (cosine >= `duplicateThreshold`).
  No model-written text is ever posted. Never removes labels, closes, edits, merges or pushes.
- Acts once per item, only on items created after it first saw the repo, at most
  `maxActionsPerRepo` per repo per run.

## Setup

1. Configure the GitHub App with the permissions above and the signed webhook in [the CI guide](../ci/README.md). Subscribe to Workflow job and Push.
2. On desu: App ID in `/var/lib/secrets/triage-app-id`, generated private key in
   `/var/lib/secrets/triage-app-key.pem` (root, 0600).
3. Deploy desu and **reboot** (nouveau -> nvidia needs it).
4. Install the App on any account/org in `owners` and pick repos. Adding an org outside the
   list = add it to `desu.triage.owners`.

## Trial / calibration

`GH_TOKEN=$(gh auth token) triage --repo OWNER/NAME --backtest 25` reads only and prints decisions.
Calibrated on desu-renai/renai (2026-12-16): reworded real duplicate 0.88, related-but-different
<= 0.81, so the threshold is 0.87.

## Automatic mutation testing on worker

Installing Desmonika on a trusted account in `desu.triage.owners` and granting
Contents access enrolls its active repositories. Only grant access where you
trust the default branch to execute code on worker. The worker runs builds as a
dedicated system user with access to Claude authentication and a repository-scoped
read token. It cannot read the GitHub App key. The publisher separately requests
write access and can open a draft PR. Never print the dispatch file job.json.

The signed push webhook on desu wakes worker via Wake-on-LAN. While awake,
worker scans every five minutes and watches for local mutation results.
A 02:00 Copenhagen wake catches missed deliveries and pending retries.
The scheduler reads default branch heads from GitHub, records the
commits between observed heads, and supersedes pending older work. Already
running jobs finish. The initial scan queues current non-fork heads. Forks
start with the next default-branch update. A repository without a Cargo manifest
is skipped. PR branches do not trigger this service.

On worker, use the read-only history command with sudo.

```sh
sudo desmonika-history
sudo desmonika-history --runs --limit 100 blockgameentity/hdiffpatch-rs
sudo desmonika-history --mutants --limit 100 blockgameentity/hdiffpatch-rs
journalctl -u desmonika -u desmonika-worker
```

The SQLite database at /var/lib/desmonika/history.sqlite keeps queue decisions,
attempts and last tested package revisions. An attempt can fail before testing
starts. Successful job reports are retained under /var/lib/desmonika-worker/reports
by run ID for 30 days. The scheduler retries failed current heads after a day.

A first baseline tests the workspace at the shallowest Cargo manifest. Where
several unrelated manifests exist at that depth, only the first is selected.
For incremental runs the worker enumerates cargo-mutants candidates across
the workspace. A mutation key includes the package, file, function, relative
operator span, mutation kind and replacement. The worker hashes the function
text, groups callers and callees using Rust identifiers, and hashes shared
inputs including test code, manifests, the lockfile, tool versions and flags.
A line shift alone can reuse a previous result. Ambiguous identities run again.
The identifier heuristic cannot resolve all macro expansions or dynamic dispatch.

The worker stores baseline outcomes and timestamps in
`/var/lib/desmonika-worker/mutants.sqlite`. It reuses caught, missed and
unviable results for 30 days, retries timeouts, and prunes records after
30 days. The after pass runs the same selected identities against generated
edits and never populates the baseline cache. The worker rejects comparisons
if the selected identities disappear or if a pass returns incomplete results.
The run ledger reports examined and reused counts separately. Reused survivors
are excluded from the new comparison. Earlier runs have no cache counts.

Changes to dependencies or integration tests, incomplete comparisons,
nested workspaces and 30-day refreshes trigger full passes. Identical Git
trees can reuse a result for up to 30 days. External changes to floating
dependencies may go undetected until a full pass.

The scheduler admits one local job when hub reports at least three free CPU
cores on worker in a sample less than 150 seconds old. CI remains on desu.
CPU and IO weights
remain low throughout a run. The defaults are two CPU cores, 6 GiB, three
hours and a USD 5 Claude CLI budget per invocation. The Rust worker runs
cargo-mutants directly at the selected commit.
The publisher checks that fewer mutants survived, more were caught, the head
is current, and no existing mutation PR is open. Review generated Rust diffs
before merging. Publication is never an automatic merge.
