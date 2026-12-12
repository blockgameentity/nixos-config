# mutq: cargo-mutants on the server, fixes as pull requests

`mutq add OWNER/REPO` on any host queues a job on `desu`. The job:

1. clones the repo with `gh` (any repo the server's `gh` login can see) and
   branches `mutq/<timestamp>` off the default branch, or `--base BRANCH`;
2. runs `cargo mutants` on it, inside the repo's flake dev shell when its
   flake has a default one (nextest when `.config/nextest.toml` exists);
3. runs Claude Code headless on the results: add or strengthen tests for the
   mutants that survived, remove tests that catch nothing, verify per file
   (prompt: `packages/mutq/src/prompt.md`);
4. runs `cargo mutants` again on the result;
5. commits, pushes and opens a PR with the before/after counts and Claude's
   summary. The PR is a draft if more mutants survive than before.

No changes means no PR. A failed job keeps its clone under `~/mutq/work` for
inspection; a finished one deletes it. The text reports of every job stay in
`~/mutq/reports`.

```
mutq add owner/repo              # or a github.com URL; --base dev for another branch
mutq status                      # the queue (pueue group "mutq", one job at a time)
mutq log 3 / mutq follow 3       # a job's output
mutq cancel 3                    # stop it, or drop it from the queue
```

Elsewhere than `desu` each command is forwarded over Tailscale SSH
(`MUTQ_HOST`, default `desu@desu`). On the server, `MUTQ_JOBS` (default 4,
`desu.mutq.jobs`) is passed to `cargo mutants --jobs`.

## What Claude may do

Claude runs with `--permission-mode acceptEdits` and an allowlist: the file
tools inside the clone, and shell commands starting with `cargo`. Read-only
commands are allowed by Claude Code itself. Everything else is refused in
print mode, including `git`, `gh`, `curl` and writes outside the clone, so it
cannot push or reach the network beyond its own API; mutq does the commit,
push and PR itself. `cargo` still runs the repo's build scripts and tests, as
any build of that repo would.

## Setup on the server

Once, on `desu`:

- `gh auth login`: the job clones, pushes and opens PRs as that account, and
  passes its token to Nix for private flake inputs.
- `claude`: log in (already done if Claude Code has been used there).

The queue itself is the `pueued` user service (`home/mutq.nix`), kept running
without a login by `users.users.desu.linger`. It runs in `user-1000.slice`,
whose CPU and IO weight is lowered in `hosts/desu/configuration.nix`, so the
services and CI runners come first under contention.
