"""One JIT runner per disposable VM. No GitHub management token enters the VM."""
import argparse
import io
import json
import os
import re
import shutil
import signal
import subprocess
import tarfile
import tempfile
import urllib.error
import urllib.request
import uuid
from collections.abc import Callable
from pathlib import Path
from typing import Any


def read_json(path):
    try:
        return json.loads(path.read_text())
    except (OSError, ValueError) as error:
        raise RuntimeError("Invalid controller configuration or recovery journal") from error


def remove_tree(path):
    try:
        shutil.rmtree(path)
    except OSError as error:
        raise RuntimeError("Cannot remove disposable VM state; refusing reuse") from error


def api_path(target):
    kind, name = target
    target = (kind, name)
    if kind == 'repository':
        if not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9_.-]*/[A-Za-z0-9][A-Za-z0-9_.-]*', name):
            raise ValueError("Expected owner/repository")
        return f'repos/{name}'
    if kind == 'organization':
        if not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9-]*', name):
            raise ValueError("Invalid organization")
        return f'orgs/{name}'
    raise ValueError("Invalid runner target")


# Read-only repository settings the admission policy checks (GET only).
POLICY_ENDPOINTS = {
    '/policy/repository': '',
    '/policy/fork-approval': '/actions/permissions/fork-pr-contributor-approval',
    '/policy/workflow': '/actions/permissions/workflow',
}


def api(token, target, method, suffix, data=None):
    path = api_path(target)
    if suffix in POLICY_ENDPOINTS:
        if method != 'GET' or target[0] != 'repository':
            raise ValueError("Policy endpoints are repository GETs")
        url = f"https://api.github.com/{path}{POLICY_ENDPOINTS[suffix]}"
    elif re.fullmatch(r'/(generate-jitconfig|runner-groups|[0-9]+)', suffix):
        # Runner groups are a sibling of runners (/actions/runner-groups), not a
        # sub-resource; /actions/runners/runner-groups is a 404.
        endpoint = ("actions/runner-groups?per_page=100" if suffix == '/runner-groups'
                    else f"actions/runners{suffix}")
        url = f"https://api.github.com/{path}/{endpoint}"
    else:
        raise ValueError("Invalid GitHub API operation")
    request = urllib.request.Request(
        url,
        data=None if data is None else json.dumps(data).encode(), method=method,
        headers={"Authorization": f"Bearer {token}", "Accept": "application/vnd.github+json",
                 "X-GitHub-Api-Version": "2022-11-28", "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(request, timeout=30) as response:  # noqa: S310 -- fixed HTTPS GitHub origin, validated path
            body = response.read()
            return json.loads(body) if body else None
    except urllib.error.HTTPError as error:
        # Never print response/request bodies: JIT configuration is a credential.
        if method == "DELETE" and error.code == 404:
            return None
        raise RuntimeError(f"GitHub {method} failed: HTTP {error.code}") from None


def target_of(cfg):
    repository = cfg.get('repository')
    organization = cfg.get('organization')
    if bool(repository) == bool(organization):
        raise ValueError("Configure exactly one repository or organization")
    if organization and not cfg.get('runnerGroup'):
        raise ValueError("Organization runners require a named, restricted runner group")
    return ('organization', organization) if organization else ('repository', repository)


def runner_group(cfg, token, api_call):
    # A named group makes the repository/workflow restriction explicit. Group 1
    # is used only for repository registration, never silently for organizations.
    groups = api_call(token, target_of(cfg), 'GET', '/runner-groups')
    matches = [group for group in groups['runner_groups']
               if group['name'] == cfg['runnerGroup']]
    if len(matches) != 1:
        raise RuntimeError("Configured GitHub runner group is missing or ambiguous")
    return matches[0]


def admit(cfg, token, api_call):
    """Check GitHub's settings against the pool's trust level; return the runner group id.

    Runs before every registration, so a setting changed on GitHub takes effect on
    the next job. Fails closed: any mismatch, or an unreadable setting, refuses the job.

    private: the pool serves only private repositories. An organization group must not
      allow public repositories; a repository must be private.
    public: one public repository whose fork pull requests run only after a maintainer
      approves them, with a read-only GITHUB_TOKEN that cannot approve pull requests.
    """
    trust = cfg.get('trust', 'private')
    target = target_of(cfg)
    if trust not in ('private', 'public'):
        raise ValueError("trust must be 'private' or 'public'")
    if cfg.get('organization'):
        if trust == 'public':
            raise ValueError("Public pools are repository-scoped; organization pools are private")
        group = runner_group(cfg, token, api_call)
        if group['allows_public_repositories'] is not False:
            raise RuntimeError("Admission refused: the private pool's runner group allows public repositories")
        return group['id']
    repository = api_call(token, target, 'GET', '/policy/repository')
    if trust == 'private':
        if repository.get('private') is not True:
            raise RuntimeError("Admission refused: a private pool's repository is not private")
        return 1
    approval = api_call(token, target, 'GET', '/policy/fork-approval')
    if approval.get('approval_policy') != 'all_external_contributors':
        raise RuntimeError("Admission refused: fork pull requests must need approval for all external contributors")
    workflow = api_call(token, target, 'GET', '/policy/workflow')
    if workflow.get('default_workflow_permissions') != 'read' or workflow.get('can_approve_pull_request_reviews') is not False:
        raise RuntimeError("Admission refused: GITHUB_TOKEN must default to read-only and not approve pull requests")
    return 1


# macOS guests (docs/macos-ci.md): QEMU's stock devices, as reims-vgpu's reims-ctl gives an
# x86-64 macOS VM on vmware-svga, booted by OpenCore on OVMF.
MACOS_OSK = 'ourhardworkbythesewordsguardedpleasedontsteal(c)AppleComputerInc'
MACOS_CPU = ('Skylake-Client-noTSX-IBRS,kvm=on,vendor=GenuineIntel,+invtsc,vmware-cpuid-freq=on,'
             '+ssse3,+sse4.2,+popcnt,+avx,+aes,+xsave,+xsaveopt,check')
JOB_DIR = 'desu-ci-job'


def macos_job_disk(path, address, jit, runner, script):
    """The job a macOS guest reads: a tar archive on a raw disk of its own.

    macOS has no fw_cfg driver, so the golden image's job.sh instead looks for a disk
    whose first member is desu-ci-job/, and runs its run.sh (ci/macos/run.sh), which
    takes the address, the JIT configuration and the runner from it."""
    with tarfile.open(path, 'w', format=tarfile.USTAR_FORMAT) as tar:
        folder = tarfile.TarInfo(JOB_DIR)
        folder.type = tarfile.DIRTYPE
        folder.mode = 0o700
        tar.addfile(folder)
        for name, data in (('address', address.encode()), ('jit', jit.encode())):
            info = tarfile.TarInfo(f'{JOB_DIR}/{name}')
            info.size = len(data)
            info.mode = 0o600
            tar.addfile(info, io.BytesIO(data))
        tar.add(runner, arcname=f'{JOB_DIR}/runner.tar.gz')
        tar.add(script, arcname=f'{JOB_DIR}/run.sh')
    # Whole MiB, so the guest's disk ends on a sector.
    size = path.stat().st_size
    with path.open('r+b') as disk:
        disk.truncate(-(-size // 2**20) * 2**20)


def macos_command(cfg, work):
    m = cfg['macos']
    cpus = cfg['cpus']
    return [cfg['qemu'], '-nodefaults',
            '-sandbox', 'on,obsolete=deny,elevateprivileges=deny,spawn=deny,resourcecontrol=deny',
            '-machine', 'q35,sata=off', '-accel', 'kvm', '-cpu', MACOS_CPU,
            '-smp', f'{cpus},sockets=1,cores={cpus},threads=1', '-m', str(cfg['memoryMiB']),
            '-display', 'none', '-serial', 'none', '-monitor', 'none', '-no-reboot',
            '-global', 'ICH9-LPC.acpi-pci-hotplug-with-bridge-support=off',
            '-global', 'ICH9-LPC.disable_s3=1',
            '-device', 'pcie-root-port,bus=pcie.0,addr=0x1,slot=1',
            '-device', f'isa-applesmc,osk={MACOS_OSK}',
            '-drive', f"if=pflash,format=raw,readonly=on,file={m['ovmfCode']}",
            '-drive', f"if=pflash,format=raw,file={work / 'vars.fd'}",
            '-smbios', 'type=2',
            '-device', 'ich9-ahci,id=sata,addr=0x2',
            '-drive', f"id=opencore,if=none,format=qcow2,snapshot=on,file={m['opencore']}",
            '-device', 'ide-hd,bus=sata.2,drive=opencore,bootindex=1',
            '-drive', f"id=disk,if=none,format=qcow2,discard=unmap,file={work / 'disk.qcow2'}",
            '-device', 'nvme,drive=disk,serial=desu-ci,addr=0xa',
            # Writable: QEMU's SATA disks cannot be read-only. It is this job's own file, deleted
            # with the overlay.
            '-drive', f"id=job,if=none,format=raw,file={work / 'job.tar'}",
            '-device', 'ide-hd,bus=sata.3,drive=job',
            '-netdev', f"tap,id=net0,ifname={cfg['tap']},script=no,downscript=no",
            '-device', 'virtio-net-pci,netdev=net0,addr=0x3',
            '-vga', 'none', '-device', 'vmware-svga,addr=0x4']


def linux_command(cfg, work, credential):
    # -nodefaults: no default VGA, floppy, CD-ROM, parallel port or NIC; only the
    # devices below exist. -sandbox: QEMU's seccomp filter, as libvirt enables
    # it, so a guest that compromises QEMU cannot exec, fork, raise privileges
    # or use obsolete syscalls.
    return [cfg['qemu'], '-nodefaults',
            '-sandbox', 'on,obsolete=deny,elevateprivileges=deny,spawn=deny,resourcecontrol=deny',
            '-enable-kvm', '-cpu', 'host', '-smp', str(cfg['cpus']),
            '-m', str(cfg['memoryMiB']), '-display', 'none', '-serial', 'none',
            '-monitor', 'none', '-no-reboot', '-nic',
            f"tap,ifname={cfg['tap']},script=no,downscript=no,model=virtio-net-pci",
            '-drive', f"file={work / 'disk.qcow2'},format=qcow2,if=virtio",
            '-fw_cfg', f"name=opt/runner,file={credential}",
            '-fw_cfg', f"name=opt/address,string={cfg['address']}"]


def run_once(cfg, token, state, api_call=api, popen: Callable[..., Any] = subprocess.Popen):
    target = target_of(cfg)
    pending = state / "registration.json"
    # Recover registrations left by power loss or a failed DELETE. Fail closed if cleanup fails.
    if pending.exists():
        old = read_json(pending)
        old_target = tuple(old['target']) if 'target' in old else ('repository', old['repo'])
        api_call(token, old_target, "DELETE", f"/{old['id']}")
        pending.unlink()
    for old in state.glob("job-*"):
        if old.is_dir():
            remove_tree(old)
    if shutil.disk_usage(state).free < cfg['minimumFreeGiB'] * 1024**3:
        raise RuntimeError("Admission refused: insufficient free disk space")
    group_id = admit(cfg, token, api_call)
    work = Path(tempfile.mkdtemp(prefix="job-", dir=state))
    process = None
    try:
        macos = cfg.get('guest', 'linux') == 'macos'
        # A macOS overlay keeps its golden disk's size; the guest's APFS fills that disk.
        size = [] if macos else [f"{cfg['diskGiB']}G"]
        subprocess.run([cfg['qemuImg'], 'create', '-q', '-f', 'qcow2', '-F', 'qcow2',
                        '-b', cfg['image'], str(work / 'disk.qcow2'), *size], check=True)
        if macos:
            # The golden image's NVRAM, which holds its startup disk.
            shutil.copyfile(cfg['macos']['ovmfVars'], work / 'vars.fd')
        registration = api_call(token, target, 'POST', '/generate-jitconfig', {
            'name': f"{cfg['name']}-{uuid.uuid4().hex[:12]}",
            'runner_group_id': group_id,
            'labels': cfg['labels'], 'work_folder': '_work'})
        pending.write_text(json.dumps({'target': target, 'id': registration['runner']['id']}))
        # Sync the recovery journal before launching any guest.
        with pending.open('rb') as journal:
            os.fsync(journal.fileno())
        credential = work / 'jit'
        credential.write_text(registration['encoded_jit_config'])
        credential.chmod(0o600)
        if macos:
            macos_job_disk(work / 'job.tar', cfg['address'], registration['encoded_jit_config'],
                           cfg['macos']['runner'], cfg['macos']['jobScript'])
            cmd = macos_command(cfg, work)
        else:
            cmd = linux_command(cfg, work, credential)
        process = popen(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        try:
            process.wait(timeout=cfg['ttlSeconds'])
        except subprocess.TimeoutExpired:
            process.terminate()
            try:
                process.wait(timeout=15)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
    finally:
        if process is not None and process.poll() is None:
            process.kill()
            process.wait()
        # Remove all writable VM state even when GitHub is unavailable.
        remove_tree(work)
        if pending.exists():
            old = read_json(pending)
            api_call(token, tuple(old['target']), 'DELETE', f"/{old['id']}")
            pending.unlink()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('config')
    args = parser.parse_args()
    os.umask(0o077)
    cfg = read_json(Path(args.config))
    token = (Path(os.environ['CREDENTIALS_DIRECTORY']) / 'github-token').read_text().strip()
    state = Path(os.environ['STATE_DIRECTORY'])
    def stop(*_):
        raise SystemExit(0)
    signal.signal(signal.SIGTERM, stop)
    run_once(cfg, token, state)


if __name__ == '__main__':
    main()
