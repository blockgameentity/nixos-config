#!/usr/bin/env python3
"""Read-only Linux disk inventory and Btrfs RAID1 capacity estimates."""
import argparse
import json
import os
import subprocess
import sys
from pathlib import Path

COMMANDS = {
    "block_devices": ["lsblk", "-e7", "-b", "-J", "-o", "NAME,PATH,SIZE,MODEL,SERIAL,TRAN,ROTA,FSTYPE,UUID,MOUNTPOINTS"],
    "mounts": ["findmnt", "--json"],
    "filesystem_ids": ["blkid"],
    "btrfs": ["btrfs", "filesystem", "show"],
    "nvme": ["nvme", "list", "-o", "json"],
    "smart_scan": ["smartctl", "--scan-open"],
}


def command(argv):
    try:
        result = subprocess.run(argv, capture_output=True, text=True, timeout=30, check=False)
        return {"command": argv, "exit_code": result.returncode,
                "stdout": result.stdout, "stderr": result.stderr}
    except (OSError, subprocess.TimeoutExpired) as error:
        return {"command": argv, "error": str(error)}


def capacity(device_bytes):
    """Theoretical two-copy Btrfs capacity in bytes, excluding all overhead."""
    sizes = sorted(int(value) for value in device_bytes)
    if not sizes or any(value <= 0 for value in sizes):
        raise ValueError("device sizes must be positive integers")
    if len(sizes) == 1:
        return 0
    return min(sum(sizes) // 2, sum(sizes) - sizes[-1])


def redact(value, include_serials=False):
    if isinstance(value, dict):
        return {key: item if include_serials or key.lower() != "serial" else "<redacted>"
                for key, item in ((key, redact(item, include_serials)) for key, item in value.items())}
    if isinstance(value, list):
        return [redact(item, include_serials) for item in value]
    return value


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, help="write JSON here instead of stdout")
    parser.add_argument("--include-serials", action="store_true",
                        help="include serial numbers (sensitive; do not commit the report)")
    parser.add_argument("--capacity", nargs="+", type=int, metavar="BYTES",
                        help="calculate a theoretical estimate from supplied byte sizes only")
    args = parser.parse_args(argv)
    if args.capacity is not None:
        report = {"devices_bytes": args.capacity, "theoretical_raid1_bytes": capacity(args.capacity),
                  "warning": "Excludes EFI, LUKS, Btrfs metadata, system use, free-space reserve and media health."}
    else:
        if os.name != "posix" or not Path("/sys/class/block").exists():
            parser.error("hardware inventory requires Linux")
        report = {name: command(argv) for name, argv in COMMANDS.items()}
        by_id = Path("/dev/disk/by-id")
        report["stable_ids"] = sorted(os.listdir(by_id)) if by_id.is_dir() else []
        report["warning"] = "Read-only inventory. Serials are redacted by default; never infer disk type from name or rotation flag alone."
    encoded = json.dumps(redact(report, args.include_serials), indent=2) + "\n"
    if args.output:
        args.output.write_text(encoded)
    else:
        sys.stdout.write(encoded)


if __name__ == "__main__":
    main()
