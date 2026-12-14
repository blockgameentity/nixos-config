"""macOS runner: one disposable Tart VM per job, like the Linux KVM pools.

Each job gets a fresh APFS clone of a pinned macOS image, booted headless with
Softnet (the guest reaches only globally routable addresses minus the blocked
origin, never the host, LAN or tailnet), and deleted afterwards with its
registration. Only the job's short-lived JIT credential enters the guest, over
stdin. The pool is private: admission (controller.admit) refuses jobs unless the
repository is private, since public repositories use GitHub-hosted macOS runners.

Apple permits macOS guests only on Apple hardware, two at a time; this runs one.
"""
import json
import os
import subprocess
import sys
import time
import uuid
from collections.abc import Callable
from pathlib import Path
from typing import Any

from controller import admit, api, read_json, target_of

VM_PREFIX = 'desu-ci-'

# Runs in the guest as the image's user. The runner tarball is the host's
# read-only share; the JIT configuration arrives on stdin, never in argv.
GUEST_SCRIPT = r'''
set -eu
IFS= read -r jit
share="/Volumes/My Shared Files/runner/actions-runner.tar.gz"
for _ in $(seq 60); do [ -f "$share" ] && break; sleep 1; done
mkdir -p "$HOME/actions-runner"
cd "$HOME/actions-runner"
tar xzf "$share"
exec ./run.sh --jitconfig "$jit"
'''


def tart_vms(cfg, run):
    listed = run([cfg['tart'], 'list', '--format', 'json'], check=True, capture_output=True, text=True)
    return [vm['Name'] for vm in json.loads(listed.stdout or '[]') if vm.get('Source') == 'local']


def delete_vm(cfg, name, run):
    run([cfg['tart'], 'stop', name], check=False, capture_output=True)
    run([cfg['tart'], 'delete', name], check=True, capture_output=True)


def blocked(cfg):
    cidrs = list(cfg.get('blockedIPv4', []))
    path = cfg.get('blockedIPv4File')
    if path:
        lines = Path(path).read_text().splitlines()
        cidrs += [line.strip() for line in lines if line.strip() and not line.lstrip().startswith('#')]
        if not cidrs:
            raise RuntimeError("blockedIPv4File is empty; refusing guest networking")
    return cidrs


def wait_for_agent(cfg, name, run, sleep=time.sleep, timeout=300):
    """The guest agent answers once macOS has booted."""
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if run([cfg['tart'], 'exec', name, 'true'], check=False, capture_output=True).returncode == 0:
            return
        sleep(5)
    raise RuntimeError("Guest agent did not come up")


def run_once(cfg, token, state, api_call=api,
             run: Callable[..., Any] = subprocess.run, popen: Callable[..., Any] = subprocess.Popen):
    target = target_of(cfg)
    if cfg.get('trust', 'private') != 'private':
        raise ValueError("The macOS pool is private; public repositories use GitHub-hosted macOS")
    pending = state / 'registration.json'
    # Recover registrations and VMs left by power loss or a failed cleanup. Fail closed.
    if pending.exists():
        old = read_json(pending)
        api_call(token, tuple(old['target']), 'DELETE', f"/{old['id']}")
        pending.unlink()
    for name in tart_vms(cfg, run):
        if name.startswith(VM_PREFIX):
            delete_vm(cfg, name, run)
    block = blocked(cfg)
    group_id = admit(cfg, token, api_call)
    name = VM_PREFIX + uuid.uuid4().hex[:12]
    vm = None
    try:
        run([cfg['tart'], 'clone', cfg['image'], name], check=True, capture_output=True)
        run([cfg['tart'], 'set', name, '--cpu', str(cfg['cpus']), '--memory', str(cfg['memoryMiB'])],
            check=True, capture_output=True)
        registration = api_call(token, target, 'POST', '/generate-jitconfig', {
            'name': name, 'runner_group_id': group_id,
            'labels': cfg['labels'], 'work_folder': '_work'})
        pending.write_text(json.dumps({'target': target, 'id': registration['runner']['id']}))
        with pending.open('rb') as journal:
            os.fsync(journal.fileno())
        command = [cfg['tart'], 'run', '--no-graphics', '--net-softnet',
                   f"--dir=runner:{cfg['runnerDir']}:ro"]
        if block:
            command.append('--net-softnet-block=' + ','.join(block))
        vm = popen(command + [name], stdin=subprocess.DEVNULL,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        wait_for_agent(cfg, name, run)
        try:
            run([cfg['tart'], 'exec', '-i', name, '/bin/bash', '-c', GUEST_SCRIPT],
                input=registration['encoded_jit_config'] + '\n', text=True,
                check=False, timeout=cfg['ttlSeconds'])
        except subprocess.TimeoutExpired:
            pass
    finally:
        if vm is not None and vm.poll() is None:
            vm.terminate()
            try:
                vm.wait(timeout=30)
            except subprocess.TimeoutExpired:
                vm.kill()
                vm.wait()
        if name in tart_vms(cfg, run):
            delete_vm(cfg, name, run)
        if pending.exists():
            old = read_json(pending)
            api_call(token, tuple(old['target']), 'DELETE', f"/{old['id']}")
            pending.unlink()


def main():
    os.umask(0o077)
    cfg = read_json(Path(sys.argv[1]))
    state = Path(cfg['stateDir'])
    state.mkdir(mode=0o700, parents=True, exist_ok=True)
    token = Path(cfg['tokenFile']).read_text().strip()
    run_once(cfg, token, state)


if __name__ == '__main__':
    main()
