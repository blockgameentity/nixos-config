# Triage bot

A GitHub App that labels new issues and pull requests and points out likely duplicate issues.
Runs on desu (modules/triage.nix, triage/triage.py) with Qwen3-4B-Instruct-2507 and
Qwen3-Embedding-0.6B under llama.cpp (Vulkan) on the GTX 1060 (proprietary 580 legacy driver).

## Security

- Polls every 5 minutes; no webhook, so nothing inbound. llama servers listen on 127.0.0.1 only.
- App permissions: Issues write, Pull requests write, Metadata read. No contents/actions/admin.
- Installations on owners outside `desu.triage.owners` are ignored.
- Labels only items that have none, only from the repo's labels minus `denyLabels` (globs),
  constrained by JSON schema and re-checked; at most `maxLabels`.
- Only comment: a fixed text naming the similar issue's number (cosine >= `duplicateThreshold`).
  No model-written text is ever posted. Never removes labels, closes, edits, merges or pushes.
- Acts once per item, only on items created after it first saw the repo, at most
  `maxActionsPerRepo` per repo per run.

## Setup

1. Create the App: https://github.com/settings/apps/new?name=desu-triage&url=https://github.com/blockgameentity/nixos-config&public=true&webhook_active=false&issues=write&pull_requests=write&metadata=read
2. On desu: App ID in `/var/lib/secrets/triage-app-id`, generated private key in
   `/var/lib/secrets/triage-app-key.pem` (root, 0600).
3. Deploy desu and **reboot** (nouveau -> nvidia needs it).
4. Install the App on any account/org in `owners` and pick repos. Adding an org outside the
   list = add it to `desu.triage.owners`.

## Trial / calibration

`GH_TOKEN=$(gh auth token) triage --repo OWNER/NAME --backtest 25` reads only and prints decisions.
Calibrated on desu-renai/renai (2026-12-16): reworded real duplicate 0.88, related-but-different
<= 0.81, so the threshold is 0.87.
