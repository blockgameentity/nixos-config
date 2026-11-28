# Disposable storage/Cargo benchmarks

No measurements are committed. The suite creates fresh target directories, records compatibility
failures and separates Cargo completion from rclone write-back draining. It never mounts anything,
creates users or uses production data. `run.py` accepts only a new/empty result root and requires
explicit source/target paths. Cargo and hyperfine are installed by the shared Rust profile.

The matrix covers local source/target, NFS remote/local, local/remote, remote/remote, and equivalent
WebDAV combinations. `baseline` sets `RUSTC_WRAPPER=` and `CARGO_INCREMENTAL=0`; `sccache`,
`incremental` and `both` vary them independently. Cold builds use a unique target directory;
`--warm` deliberately reuses `target-warm` in the caller's disposable location.

## Examples

```console
# Local control (a copy of this directory outside the repository).
python3 benchmarks/storage/run.py --root /fast/results/local-control \
  --mode local --source-location local --target-location local \
  --local-source /fast/fixture/Cargo.toml --local-target /fast/targets

# NFS remote target; WebDAV source/target follows the same flags.
python3 benchmarks/storage/run.py --root /fast/results/nfs-target \
  --mode nfs --source-location local --target-location remote \
  --local-source /fast/fixture/Cargo.toml --local-target /fast/targets \
  --nfs-target /mnt/disposable-nfs/targets

# Poll rclone's write-back queue until the provided check succeeds.
python3 benchmarks/storage/run.py ... \
  --rclone-drain rclone rc --url http://127.0.0.1:5572 --user test --pass test vfs/queue-settled
```

Use an isolated rclone remote and account. A possible experimental WebDAV mount is:

```console
rclone mount oxicloud: /home/user/mnt/disposable \
  --vfs-cache-mode full --vfs-cache-max-size 20G --vfs-cache-max-age 24h \
  --vfs-write-back 5s --file-perms 0755 --log-level INFO
```

Adapt the remote and cache paths to the test account. Measure `rclone rc vfs/stats` or
`rclone rc vfs/queue-settled` only if the running rclone version exposes those endpoints. A
successful Cargo exit does not imply the write-back queue is empty. Record executable/lock/rename/
proc-macro failures verbatim in `result.json`; do not convert them into synthetic performance data.

For hyperfine comparisons, wrap each independent invocation in a dedicated result root. Collect
metadata latency, throughput and network bytes with `strace -c`, `time -v`, `ss -ti` or filesystem
specific tooling as separate observations. These optional tools are not required by the runner and
no unmeasured results are inferred.
