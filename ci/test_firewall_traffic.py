"""Exercise guest forwarding in an isolated namespace; never touch the host firewall.

Run as root inside: unshare --user --map-root-user --net --mount
CI_FIREWALL_RULES must name the generated ci-firewall.nft file.
CI_POOL selects the pool's tap by number (default 1) and CI_TRUST says what the
generated rules give that pool: "private" (SSH allowed, no limits, the default)
or "public" (no SSH, new connections rate-limited).
"""
import os
import subprocess
import time
from pathlib import Path


def run(*command, namespace=None, check=True):
    if namespace:
        command = ('ip', 'netns', 'exec', namespace, *command)
    return subprocess.run(command, check=check, capture_output=True, text=True)


# 300 simultaneous connection attempts; prints how many complete within one
# second. A public pool lets through its burst (5x the rate) plus about one
# second's rate. Aimed at LISTENER on 443, which accepts as fast as the kernel
# queues, so only the firewall decides what fails.
BURST = '''
import select, socket, time
socks = []
for _ in range(300):
    s = socket.socket()
    s.setblocking(False)
    s.connect_ex(("8.8.8.2", 443))
    socks.append(s)
pending, ok, end = set(socks), 0, time.monotonic() + 1
while pending and time.monotonic() < end:
    _, ready, _ = select.select([], list(pending), [], max(0, end - time.monotonic()))
    for s in ready:
        pending.discard(s)
        ok += s.getsockopt(socket.SOL_SOCKET, socket.SO_ERROR) == 0
print(ok)
'''

LISTENER = '''
import socket
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("8.8.8.2", 443))
s.listen(4096)
while True:
    s.accept()[0].close()
'''


def main():
    pool = int(os.environ.get('CI_POOL', '1'))
    trust = os.environ.get('CI_TRUST', 'private')
    assert trust in ('private', 'public'), trust
    tap, net = f'ci-tap{pool}', f'10.203.{pool}'
    run('mount', '--make-rprivate', '/')
    run('mount', '-t', 'tmpfs', 'tmpfs', '/run')
    rules = Path(os.environ['CI_FIREWALL_RULES']).read_text().replace('ci_isolation', 'ci_isolation_test')
    rules = '\n'.join(line.replace(' drop', ' counter drop').replace(' accept', ' counter accept') if not line.lstrip().startswith('type ') else line for line in rules.splitlines())
    # Guest -> host-router -> outside HTTP server. All three networks are disposable.
    run('ip', 'link', 'add', tap, 'type', 'veth', 'peer', 'name', 'guest0')
    run('ip', 'link', 'add', 'out0', 'type', 'veth', 'peer', 'name', 'outside0')
    run('ip', 'netns', 'add', 'ci-guest-test')
    run('ip', 'netns', 'add', 'ci-outside-test')
    run('ip', 'link', 'set', 'guest0', 'netns', 'ci-guest-test')
    run('ip', 'link', 'set', 'outside0', 'netns', 'ci-outside-test')
    run('ip', 'addr', 'add', f'{net}.1/30', 'dev', tap)
    run('ip', 'addr', 'add', '8.8.8.1/24', 'dev', 'out0')
    run('ip', 'link', 'set', tap, 'up')
    run('ip', 'link', 'set', 'out0', 'up')
    run('ip', 'addr', 'add', f'{net}.2/30', 'dev', 'guest0', namespace='ci-guest-test')
    run('ip', 'link', 'set', 'lo', 'up', namespace='ci-guest-test')
    run('ip', 'link', 'set', 'guest0', 'up', namespace='ci-guest-test')
    run('ip', 'route', 'add', 'default', 'via', f'{net}.1', namespace='ci-guest-test')
    run('ip', 'addr', 'add', '8.8.8.2/24', 'dev', 'outside0', namespace='ci-outside-test')
    run('ip', 'link', 'set', 'lo', 'up', namespace='ci-outside-test')
    run('ip', 'link', 'set', 'outside0', 'up', namespace='ci-outside-test')
    run('ip', 'route', 'add', f'{net}.0/30', 'via', '8.8.8.1', namespace='ci-outside-test')
    run('sysctl', '-w', 'net.ipv4.ip_forward=1')
    run('iptables', '-t', 'nat', '-A', 'POSTROUTING', '-s', '10.203.0.0/16',
        '!', '-o', 'ci-tap+', '-j', 'MASQUERADE')
    result = subprocess.run(['nft', '-f', '-'], input=rules, capture_output=True, text=True)
    if result.returncode:
        raise RuntimeError(result.stderr)
    servers = [subprocess.Popen(['ip', 'netns', 'exec', 'ci-outside-test', 'python3', '-m',
                                 'http.server', str(port), '--bind', '8.8.8.2'],
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
               for port in (80, 25, 22)]
    servers.append(subprocess.Popen(['ip', 'netns', 'exec', 'ci-outside-test', 'python3', '-c', LISTENER],
                                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL))
    servers.append(subprocess.Popen(['python3', '-m', 'http.server', '80', '--bind', f'{net}.1'],
                                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL))
    try:
        time.sleep(0.5)
        def guest_probe(port, address='8.8.8.2'):
            result = run('python3', '-c',
                         f'import socket; s=socket.create_connection(("{address}",{port}),1); s.close()',
                         namespace='ci-guest-test', check=False)
            return result.returncode == 0
        assert guest_probe(80), 'Allowed public HTTP was blocked'
        assert not guest_probe(25), 'Blocked SMTP was reachable'
        assert not guest_probe(80, f'{net}.1'), 'Guest reached the host/router HTTP port'
        if trust == 'public':
            assert not guest_probe(22), 'A public pool reached outbound SSH'
        else:
            assert guest_probe(22), 'A private pool lost outbound SSH'
        # 192.168.50.0/24 simulates the LAN; the outside namespace owns this route.
        run('ip', 'addr', 'add', '192.168.50.2/24', 'dev', 'outside0', namespace='ci-outside-test')
        result = run('python3', '-c',
                     'import socket; s=socket.create_connection(("192.168.50.2",80),1); s.close()',
                     namespace='ci-guest-test', check=False)
        assert result.returncode != 0, 'Guest reached a private-network address'
        result = run('python3', '-c',
                     'import socket; s=socket.socket(socket.AF_INET6); s.connect(("::1",80)); s.close()',
                     namespace='ci-guest-test', check=False)
        assert result.returncode != 0, 'Unexpected guest IPv6 connectivity'
        # Let the probes' share of the rate limit's burst refill first.
        time.sleep(6)
        through = int(run('python3', '-c', BURST, namespace='ci-guest-test').stdout)
        if trust == 'public':
            assert through <= 150, f'{through}/300 rapid connections passed the rate limit'
        else:
            assert through == 300, f'only {through}/300 connections passed an unlimited pool'
        print(f'PASS ({trust} pool {pool}): HTTP allowed; SMTP, host, private LAN and IPv6 blocked; '
              f'SSH {"blocked" if trust == "public" else "allowed"}; {through}/300 rapid connections passed')
    finally:
        for process in servers:
            process.terminate()
            process.wait()
        run('ip', 'netns', 'delete', 'ci-guest-test')
        run('ip', 'netns', 'delete', 'ci-outside-test')


if __name__ == '__main__':
    main()
