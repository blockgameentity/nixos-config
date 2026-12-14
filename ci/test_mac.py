import json
import subprocess
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

import mac


class FakeTart:
    """Just enough of the `tart` CLI: VMs come and go with clone and delete."""

    def __init__(self, existing=()):
        self.vms = {name: 'local' for name in existing}
        self.commands = []
        self.inputs = {}
        self.agent_up_after = 0

    def __call__(self, command, check=False, input=None, **kwargs):
        assert command[0] == 'tart'
        self.commands.append(command)
        verb = command[1]
        code = 0
        stdout = ''
        if verb == 'list':
            stdout = json.dumps([{'Source': s, 'Name': n} for n, s in self.vms.items()]
                                + [{'Source': 'OCI', 'Name': 'ghcr.io/x@sha256:y'}])
        elif verb == 'clone':
            self.vms[command[3]] = 'local'
        elif verb == 'delete':
            self.vms.pop(command[2], None)
        elif verb == 'exec' and command[2:] == [command[2], 'true'] and len(command) == 4:
            if self.agent_up_after > 0:
                self.agent_up_after -= 1
                code = 1
        elif verb == 'exec':
            self.inputs[command[3]] = input
        if check and code:
            raise subprocess.CalledProcessError(code, command)
        return SimpleNamespace(returncode=code, stdout=stdout)


class MacTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.state = Path(tmp.name)
        self.cfg = {'repository': 'owner/private', 'tart': 'tart', 'image': 'ghcr.io/x@sha256:y',
                    'cpus': 4, 'memoryMiB': 8192, 'labels': ['self-hosted', 'macOS', 'ARM64'],
                    'runnerDir': '/runner', 'ttlSeconds': 60, 'blockedIPv4': ['198.51.100.7/32']}
        self.calls = []
        self.github = {'/policy/repository': {'private': True}}

        def api(token, target, method, suffix, data=None):
            self.calls.append((target, method, suffix, data))
            if method == 'POST':
                return {'runner': {'id': 42}, 'encoded_jit_config': 'SHORT-LIVED-JIT'}
            if method == 'GET':
                return self.github[suffix]
        self.api = api
        self.tart = FakeTart()
        self.vm = Mock()
        self.vm.poll.return_value = None
        self.popen = Mock(return_value=self.vm)

    def run_job(self):
        with patch('mac.time.sleep'):
            mac.run_once(self.cfg, 'HOST-TOKEN', self.state, self.api, self.tart, self.popen)

    def test_job_runs_in_an_isolated_clone_that_is_deleted(self):
        self.run_job()
        run_cmd = self.popen.call_args.args[0]
        name = run_cmd[-1]
        self.assertTrue(name.startswith('desu-ci-'))
        self.assertIn('--net-softnet', run_cmd)
        self.assertIn('--no-graphics', run_cmd)
        self.assertIn('--dir=runner:/runner:ro', run_cmd)
        self.assertIn('--net-softnet-block=198.51.100.7/32', run_cmd)
        # The credential goes over stdin only, never into any argv.
        self.assertEqual(self.tart.inputs[name], 'SHORT-LIVED-JIT\n')
        argv = ' '.join(' '.join(c) for c in self.tart.commands + [run_cmd])
        self.assertNotIn('SHORT-LIVED-JIT', argv)
        self.assertNotIn('HOST-TOKEN', argv)
        self.assertEqual(self.tart.vms, {})
        self.assertEqual(self.calls[-1][1:3], ('DELETE', '/42'))
        self.assertEqual(list(self.state.iterdir()), [])

    def test_public_repository_is_refused_before_any_vm(self):
        self.github['/policy/repository'] = {'private': False}
        with self.assertRaises(RuntimeError):
            self.run_job()
        self.assertFalse(any(c[1] == 'clone' for c in self.tart.commands))
        self.assertFalse(any(call[1] == 'POST' for call in self.calls))

    def test_public_trust_is_rejected(self):
        self.cfg['trust'] = 'public'
        with self.assertRaises(ValueError):
            self.run_job()
        self.assertEqual(self.calls, [])

    def test_leftover_vms_and_registration_are_cleaned_first(self):
        self.tart = FakeTart(existing=['desu-ci-old', 'someone-elses-vm'])
        (self.state / 'registration.json').write_text(
            json.dumps({'target': ['repository', 'owner/private'], 'id': 99}))
        self.run_job()
        self.assertEqual(self.calls[0][1:3], ('DELETE', '/99'))
        self.assertEqual(self.tart.vms, {'someone-elses-vm': 'local'})

    def test_failure_after_registration_still_cleans_up(self):
        self.popen.side_effect = OSError('Virtualization.framework refused')
        with self.assertRaises(OSError):
            self.run_job()
        self.assertEqual(self.tart.vms, {})
        self.assertEqual(self.calls[-1][1:3], ('DELETE', '/42'))
        self.assertFalse((self.state / 'registration.json').exists())

    def test_agent_that_never_answers_fails_and_cleans_up(self):
        self.tart.agent_up_after = 10**6
        with patch('mac.time.monotonic', side_effect=[0, 0, 400, 400, 400]), self.assertRaises(RuntimeError):
            self.run_job()
        self.vm.terminate.assert_called_once()
        self.assertEqual(self.tart.vms, {})

    def test_empty_blocklist_file_fails_closed(self):
        empty = self.state / 'blocked'
        empty.write_text('# nothing\n')
        self.cfg['blockedIPv4'] = []
        self.cfg['blockedIPv4File'] = str(empty)
        with self.assertRaises(RuntimeError):
            self.run_job()
        self.assertFalse(any(c[1] == 'clone' for c in self.tart.commands))


if __name__ == '__main__':
    unittest.main()
