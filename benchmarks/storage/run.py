#!/usr/bin/env python3
"""Run disposable Cargo/filesystem benchmarks; never use production data."""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import time
import uuid

MODES = ("local", "nfs", "webdav")
COMBINATIONS = tuple((mode, source, target) for mode in MODES for source in ("local", "remote")
                     for target in ("local", "remote")
                     if (mode == "local" and source == target == "local")
                     or (mode != "local" and (source == "remote" or target == "remote")))


def cargo_command(source, target, sccache=False, incremental=False):
    env = os.environ.copy()
    env["RUSTC_WRAPPER"] = "sccache" if sccache else ""
    env["CARGO_INCREMENTAL"] = "1" if incremental else "0"
    env["CARGO_TARGET_DIR"] = str(target)
    return ["cargo", "build", "--manifest-path", str(source)], env


def validate_root(path):
    resolved = path.resolve()
    if resolved == Path.home() or resolved == Path("/") or resolved == Path("/srv") or resolved == Path("/srv/storage"):
        raise ValueError(f"refusing broad benchmark root: {resolved}")
    if resolved.exists() and any(resolved.iterdir()):
        raise ValueError(f"benchmark root must be new or empty: {resolved}")
    resolved.mkdir(parents=True, exist_ok=True)
    return resolved


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, required=True, help="new or empty disposable directory")
    parser.add_argument("--local-source", type=Path, required=True)
    parser.add_argument("--local-target", type=Path, required=True)
    parser.add_argument("--nfs-source", type=Path)
    parser.add_argument("--nfs-target", type=Path)
    parser.add_argument("--webdav-source", type=Path)
    parser.add_argument("--webdav-target", type=Path)
    parser.add_argument("--mode", choices=[mode for mode, _, _ in COMBINATIONS], required=True)
    parser.add_argument("--source-location", choices=("local", "remote"), required=True)
    parser.add_argument("--target-location", choices=("local", "remote"), required=True)
    parser.add_argument("--variant", choices=("baseline", "sccache", "incremental", "both"), default="baseline")
    parser.add_argument("--warm", action="store_true")
    parser.add_argument("--rclone-drain", nargs=argparse.REMAINDER,
                        help="command polled until it exits zero (rclone rc commands are supported)")
    args = parser.parse_args(argv)
    if (args.mode, args.source_location, args.target_location) not in COMBINATIONS:
        parser.error("invalid local/NFS/WebDAV matrix combination")
    if args.source_location == "local" and not args.local_source.is_file():
        parser.error("local Cargo.toml is not a file")
    for location in ("source", "target"):
        if getattr(args, f"{location}_location") == "remote" and not getattr(args, f"{args.mode}_{location}"):
            parser.error(f"--{args.mode}-{location} is required")
    if not args.local_target.exists() or not args.local_target.is_dir():
        parser.error("local target parent must be an existing directory")
    for binary in ("cargo",):
        if not shutil.which(binary):
            parser.error(f"missing executable: {binary}")
    root = validate_root(args.root)
    remote_source = getattr(args, f"{args.mode}_source")
    remote_target = getattr(args, f"{args.mode}_target")
    source = args.local_source if args.source_location == "local" else remote_source
    target_base = args.local_target if args.target_location == "local" else remote_target
    target = target_base / f"target-{uuid.uuid4().hex}" if not args.warm else target_base / "target-warm"
    manifest = source / "Cargo.toml" if source.is_dir() else source
    if not manifest.is_file():
        parser.error(f"source manifest not found: {manifest}")
    command, env = cargo_command(manifest, target, args.variant in ("sccache", "both"),
                                args.variant in ("incremental", "both"))
    started = time.monotonic()
    result = subprocess.run(command, env=env, capture_output=True, text=True, check=False)
    cargo_seconds = time.monotonic() - started
    drained = None
    drain_seconds = None
    if args.rclone_drain:
        drain_started = time.monotonic()
        while True:
            status = subprocess.run(args.rclone_drain, capture_output=True, text=True, check=False)
            if status.returncode == 0:
                break
            if time.monotonic() - drain_started > 24 * 60 * 60:
                break
            time.sleep(1)
        drain_seconds = time.monotonic() - drain_started
        drained = status.returncode == 0
    report = {
        "mode": args.mode, "source": args.source_location, "target": args.target_location,
        "variant": args.variant, "warm": args.warm, "cargo_exit_code": result.returncode,
        "cargo_seconds": cargo_seconds, "drain_seconds": drain_seconds,
        "writeback_drained": drained, "cargo_stderr": result.stderr[-8192:],
        "target_directory": str(target),
    }
    (root / "result.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report, indent=2))
    return 0 if result.returncode == 0 and drained is not False else 1


if __name__ == "__main__":
    raise SystemExit(main())
