# mutq: cargo-mutants on the server, fixes as pull requests

`mutq add OWNER/REPO` on any host queues a job on `desu`, which runs it
itself or hands it to the worker (`hub queue`, docs/hub.md). The job:

1. clones the repo with `gh` (any repo the server's `gh` login can see) and
   branches `mutq/<timestamp>` off the default branch, or `--base BRANCH`;
2. runs `cargo mutants` on it, inside the repo's flake dev shell when its
   flake has a default one (nextest when `.config/nextest.toml` exists);
3. runs Claude Code headless on the results: add or strengthen tests for the
   mutants that survived, remove tests that catch nothing, verify per file
   (prompt: `src/prompt.md` in github.com/blockgameentity/hub);
4. runs `cargo mutants` again on the result;
5. commits, pushes and opens a PR with the before/after counts and Claude's
   summary. The PR is a draft if more mutants survive than before.

No changes means no PR. A failed job keeps its clone under `~/mutq/work` for
inspection; a finished one deletes it.

A failing test does not sink a job by itself. When the unmodified code already
fails its tests (cargo-mutants exit 4, typically a slow test hitting its
timeout on a busy server), the run is repeated; tests that fail again are left
out of that job (`-E "not test(=...)"` for nextest, `--skip` for cargo test),
at most five of them, and the PR names them. More than five means the branch
is broken and the job fails as before. After Claude, a failing baseline gets
one more try; failing twice there means its changes broke the tests. The
clone is retried three times, a minute apart. The text reports of every job stay in
`~/mutq/reports`.

```
mutq add owner/repo              # or a github.com URL; --base dev for another branch
mutq add owner/repo -p crate     # only some packages (repeat -p)
mutq add owner/repo --shards 6   # six jobs, a PR each: for big workspaces
mutq add owner/repo --no-pr      # stop before the commit; the work tree is kept
mutq status                      # the queue (pueue group "mutq", one job at a time)
mutq log 3 / mutq follow 3       # a job's output
mutq cancel 3                    # stop it, or drop it from the queue
```

Elsewhere than `desu` each command is forwarded over Tailscale SSH
(`MUTQ_HOST`, default `desu@desu`). On the server, `MUTQ_JOBS` (default 4,
`desu.mutq.jobs`) is passed to `cargo mutants --jobs`.

## Repos that need more than the host: profiles

Some repos need another toolchain or running services for their tests.
`desu.mutq.profiles` (`home/hub.nix`) lists per-repo settings, first match
wins: `repos` (`Owner/repo` or `Owner/*`), `dir` (a workspace in a
subdirectory), extra cargo-mutants `args`, cargo `env`, a `container`, and
`services`.

- **container**: cargo and cargo-mutants run in that image (`podman exec`
  into one container per job, the work tree mounted at the same path).
  With a `containerfile` mutq builds the image when it is missing, tagged with
  the file's store hash. Dependencies are fetched once with the server's
  GitHub token (private git crates); after that cargo runs offline, so the
  token is never in the container's environment. Claude itself runs on the
  host and gets a `cargo` shim into the container, kept outside the work tree.
  The registry and git caches persist in `~/mutq/cargo`.
- **services**: throwaway containers (Postgres, Redis, ...) on free
  127.0.0.1 ports, removed with the job; `env` refers to a service's port as
  `{name}`. Containers left by a killed job are removed by the next one.

The ExamWatcher repos are set up in `hosts/desu/mutq/examwatcher.nix`, from
what `~/ewmut` needed: Rust 1.100.1 with the desktop app's native libraries,
the api's three services, `desktop`'s workspace in `src-tauri`, and a build
timeout against cargo 1.100.1's occasional hang. A big package is best
queued in shards, e.g. `mutq add ExamWatcher/api -p ew-api --shards 6`.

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

The queue itself is the `pueued` user service (`home/hub.nix`), kept running
without a login by `users.users.desu.linger`. It runs in `user-1000.slice`,
whose CPU and IO weight is lowered in `hosts/desu/configuration.nix`, so the
services and CI runners come first under contention.
