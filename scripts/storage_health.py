#!/usr/bin/env python3
"""Read-only SMART, Btrfs, PCIe and filesystem health report; no self-tests."""
import argparse
import json
import os
import subprocess
import sys


def run(argv):
    try:
        result = subprocess.run(argv, capture_output=True, text=True, timeout=120, check=False)
        return {"command": argv, "exit_code": result.returncode,
                "stdout": result.stdout, "stderr": result.stderr}
    except (OSError, subprocess.TimeoutExpired) as error:
        return {"command": argv, "error": str(error)}


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("devices", nargs="*", help="explicit stable /dev/disk/by-id paths; never wildcards")
    parser.add_argument("--mount", action="append", default=[], help="Btrfs mount to inspect")
    parser.add_argument("--output", type=argparse.FileType("w"), default=sys.stdout)
    args = parser.parse_args(argv)
    for device in args.devices:
        if not device.startswith("/dev/disk/by-id/") or not os.path.exists(device):
            parser.error(f"not an existing stable disk identifier: {device}")
    report = {"warning": "Read-only; SMART overall status alone does not establish drive health."}
    report["devices"] = {device: run(["smartctl", "-a", device]) for device in args.devices}
    report["btrfs"] = {mount: run(["btrfs", "device", "stats", mount]) for mount in args.mount}
    report["btrfs_usage"] = {mount: run(["btrfs", "filesystem", "usage", mount]) for mount in args.mount}
    report["pci"] = run(["lspci", "-nn", "-k"])
    json.dump(report, args.output, indent=2)
    args.output.write("\n")


if __name__ == "__main__":
    main()
