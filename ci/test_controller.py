import io
import json
import subprocess
import tarfile
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

import controller


class Fixture(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.state = Path(self.tmp.name)
        self.cfg = {'repository': 'owner/repo', 'name': 'test', 'labels': ['ci-public-x64'],
                    'minimumFreeGiB': 0, 'qemuImg': 'qemu-img', 'qemu': 'qemu', 'image': '/image',
                    'diskGiB': 80, 'cpus': 4, 'memoryMiB': 1024, 'tap': 'ci-tap1',
                    'address': '10.203.1', 'ttlSeconds': 60}
        self.calls = []
        # What GitHub reports; tests change these to exercise admission.
        self.github = {
            '/runner-groups': {'runner_groups': [
                {'id': 7, 'name': 'Self-hosted CI', 'allows_public_repositories': False}]},
            '/policy/repository': {'private': True},
            '/policy/fork-approval': {'approval_policy': 'all_external_contributors'},
            '/policy/workflow': {'default_workflow_permissions': 'read',
                                 'can_approve_pull_request_reviews': False},
        }
        def api(token, target, method, suffix, data=None):
            self.calls.append((target, method, suffix, data))
            if method == 'POST':
                return {'runner': {'id': 42}, 'encoded_jit_config': 'SHORT-LIVED-JIT'}
            if method == 'GET':
                return self.github[suffix]
        self.api = api
        self.process = Mock()
        self.process.poll.return_value = 0
        self.process.wait.return_value = 0
        self.popen = Mock(return_value=self.process)

    def run_job(self):
        with patch('controller.subprocess.run'):
            controller.run_once(self.cfg, 'HOST-TOKEN', self.state, self.api, self.popen)


class LifecycleTests(Fixture):
    def test_success_deletes_disk_and_registration(self):
        self.run_job()
        self.assertEqual(list(self.state.iterdir()), [])
        self.assertEqual(self.calls[-1][1:3], ('DELETE', '/42'))
        command = self.popen.call_args.args[0]
        self.assertNotIn('HOST-TOKEN', ' '.join(command))
        self.assertNotIn('SHORT-LIVED-JIT', ' '.join(command))
        self.assertIn('-enable-kvm', command)
        self.assertFalse(any('virtfs' in x or 'hostfwd' in x for x in command))

    def test_timeout_terminates_guest(self):
        self.process.wait.side_effect = [subprocess.TimeoutExpired('qemu', 60), 0]
        self.run_job()
        self.process.terminate.assert_called_once()
        self.assertEqual(list(self.state.iterdir()), [])

    def test_stubborn_guest_is_killed(self):
        self.process.wait.side_effect = [subprocess.TimeoutExpired('qemu', 60),
                                         subprocess.TimeoutExpired('qemu', 15), 0]
        self.run_job()
        self.process.kill.assert_called_once()

    def test_launch_failure_still_cleans_up(self):
        self.popen.side_effect = OSError('KVM unavailable')
        with self.assertRaises(OSError):
            self.run_job()
        self.assertEqual(list(self.state.iterdir()), [])
        self.assertEqual(self.calls[-1][1:3], ('DELETE', '/42'))

    def test_recovery_deletes_previous_registration_and_disk(self):
        (self.state / 'registration.json').write_text(json.dumps({'repo': 'old/repo', 'id': 99}))
        (self.state / 'job-orphan').mkdir()
        self.run_job()
        self.assertEqual(self.calls[0][:3], (('repository', 'old/repo'), 'DELETE', '/99'))
        self.assertEqual(list(self.state.iterdir()), [])

    def test_failed_deregistration_retains_journal_not_disk(self):
        original = self.api
        def api(*args):
            if args[2] == 'DELETE':
                raise RuntimeError('offline')
            return original(*args)
        self.api = api
        with self.assertRaises(RuntimeError):
            self.run_job()
        self.assertTrue((self.state / 'registration.json').exists())
        self.assertEqual(list(self.state.glob('job-*')), [])

    def test_disk_admission_denies_before_registration(self):
        self.cfg['minimumFreeGiB'] = 10**12
        with self.assertRaises(RuntimeError):
            self.run_job()
        self.assertEqual(self.calls, [])

    def test_api_rejects_untrusted_paths(self):
        with self.assertRaises(ValueError):
            controller.api('secret', ('repository', '../bad'), 'POST', '/generate-jitconfig')
        with self.assertRaises(ValueError):
            controller.api('secret', ('repository', 'owner/repo'), 'GET', '/../../bad')

    def test_api_urls_match_github_endpoints(self):
        expected = {
            (('organization', 'org'), '/runner-groups'):
                'https://api.github.com/orgs/org/actions/runner-groups?per_page=100',
            (('organization', 'org'), '/generate-jitconfig'):
                'https://api.github.com/orgs/org/actions/runners/generate-jitconfig',
            (('repository', 'owner/repo'), '/generate-jitconfig'):
                'https://api.github.com/repos/owner/repo/actions/runners/generate-jitconfig',
            (('repository', 'owner/repo'), '/42'):
                'https://api.github.com/repos/owner/repo/actions/runners/42',
        }
        for (target, suffix), url in expected.items():
            response = Mock()
            response.__enter__ = Mock(return_value=response)
            response.__exit__ = Mock(return_value=False)
            response.read.return_value = b'{}'
            with patch('controller.urllib.request.urlopen', return_value=response) as urlopen:
                controller.api('secret', target, 'GET', suffix)
            self.assertEqual(urlopen.call_args[0][0].full_url, url)

    def test_organization_uses_named_restricted_group(self):
        self.cfg['organization'] = 'private-org'
        self.cfg['runnerGroup'] = 'Self-hosted CI'
        del self.cfg['repository']
        self.run_job()
        self.assertEqual(self.calls[0][:3], (('organization', 'private-org'), 'GET', '/runner-groups'))
        self.assertEqual(self.calls[1][3]['runner_group_id'], 7)
        self.assertEqual(self.calls[-1][:3], (('organization', 'private-org'), 'DELETE', '/42'))

    def test_organization_requires_explicit_group(self):
        self.cfg['organization'] = 'private-org'
        del self.cfg['repository']
        with self.assertRaises(ValueError):
            self.run_job()
        self.assertEqual(self.calls, [])

    def test_missing_organization_group_fails_before_registration(self):
        self.cfg['organization'] = 'private-org'
        self.cfg['runnerGroup'] = 'Wrong group'
        del self.cfg['repository']
        with self.assertRaises(RuntimeError):
            self.run_job()
        self.assertFalse(any(call[1] == 'POST' for call in self.calls))


class AdmissionTests(Fixture):
    """Fail-closed checks of GitHub's settings before any guest or registration."""

    def assert_refused(self, error=RuntimeError):
        with self.assertRaises(error):
            self.run_job()
        self.assertFalse(any(call[1] in ('POST', 'DELETE') for call in self.calls))
        self.assertEqual(list(self.state.glob('job-*')), [])
        self.popen.assert_not_called()

    def test_guest_runs_with_qemu_sandbox_and_no_default_devices(self):
        self.run_job()
        command = self.popen.call_args.args[0]
        self.assertIn('-nodefaults', command)
        sandbox = command[command.index('-sandbox') + 1]
        for part in ('on', 'obsolete=deny', 'elevateprivileges=deny', 'spawn=deny', 'resourcecontrol=deny'):
            self.assertIn(part, sandbox.split(','))

    def test_private_pool_refuses_a_public_repository(self):
        self.github['/policy/repository'] = {'private': False}
        self.assert_refused()

    def test_private_organization_pool_refuses_group_open_to_public_repositories(self):
        self.cfg.update(organization='private-org', runnerGroup='Self-hosted CI')
        del self.cfg['repository']
        self.github['/runner-groups']['runner_groups'][0]['allows_public_repositories'] = True
        self.assert_refused()

    def test_public_pool_checks_approval_and_token_before_registering(self):
        self.cfg['trust'] = 'public'
        self.github['/policy/repository'] = {'private': False}
        self.run_job()
        gets = [call[2] for call in self.calls if call[1] == 'GET']
        self.assertEqual(gets, ['/policy/repository', '/policy/fork-approval', '/policy/workflow'])
        post = next(call for call in self.calls if call[1] == 'POST')
        self.assertEqual(post[3]['runner_group_id'], 1)
        self.assertEqual(self.calls[-1][1:3], ('DELETE', '/42'))

    def test_public_pool_refuses_weaker_fork_approval(self):
        self.cfg['trust'] = 'public'
        for policy in ('first_time_contributors', 'first_time_contributors_new_to_github', None):
            self.calls.clear()
            self.github['/policy/fork-approval'] = {'approval_policy': policy}
            self.assert_refused()

    def test_public_pool_refuses_writable_or_approving_token(self):
        self.cfg['trust'] = 'public'
        for workflow in ({'default_workflow_permissions': 'write', 'can_approve_pull_request_reviews': False},
                         {'default_workflow_permissions': 'read', 'can_approve_pull_request_reviews': True},
                         {}):
            self.calls.clear()
            self.github['/policy/workflow'] = workflow
            self.assert_refused()

    def test_public_pools_are_repository_scoped(self):
        self.cfg.update(trust='public', organization='org', runnerGroup='Self-hosted CI')
        del self.cfg['repository']
        self.assert_refused(ValueError)

    def test_unknown_trust_is_refused(self):
        self.cfg['trust'] = 'trusted'
        self.assert_refused(ValueError)

    def test_policy_endpoints_are_repository_gets(self):
        with self.assertRaises(ValueError):
            controller.api('secret', ('repository', 'owner/repo'), 'PUT', '/policy/fork-approval')
        with self.assertRaises(ValueError):
            controller.api('secret', ('organization', 'org'), 'GET', '/policy/workflow')
        expected = {
            '/policy/repository': 'https://api.github.com/repos/owner/repo',
            '/policy/fork-approval':
                'https://api.github.com/repos/owner/repo/actions/permissions/fork-pr-contributor-approval',
            '/policy/workflow': 'https://api.github.com/repos/owner/repo/actions/permissions/workflow',
        }
        for suffix, url in expected.items():
            response = Mock()
            response.__enter__ = Mock(return_value=response)
            response.__exit__ = Mock(return_value=False)
            response.read.return_value = b'{}'
            with patch('controller.urllib.request.urlopen', return_value=response) as urlopen:
                controller.api('secret', ('repository', 'owner/repo'), 'GET', suffix)
            self.assertEqual(urlopen.call_args[0][0].full_url, url)


if __name__ == '__main__':
    unittest.main()


class MacosTests(Fixture):
    def setUp(self):
        super().setUp()
        runner = self.state.parent / f'{self.state.name}-runner.tar.gz'
        runner.write_bytes(b'RUNNER')
        self.addCleanup(runner.unlink)
        script = self.state.parent / f'{self.state.name}-run.sh'
        script.write_bytes(b'RUN')
        self.addCleanup(script.unlink)
        self.cfg.update({'guest': 'macos', 'macos': {
            'ovmfCode': '/golden/OVMF_CODE.fd', 'ovmfVars': '/golden/vars.fd',
            'opencore': '/golden/OpenCore.qcow2', 'runner': str(runner), 'jobScript': str(script)}})
        self.disks = []

    def run_job(self):
        def copy(src, dst):
            Path(dst).write_bytes(b'VARS')
        def popen(cmd, **kwargs):
            job = next(x for x in cmd if 'id=job' in x).split('file=')[1]
            self.disks.append(Path(job).read_bytes())
            return self.process
        self.popen = Mock(side_effect=popen)
        with patch('controller.subprocess.run') as run, patch('controller.shutil.copyfile', copy):
            controller.run_once(self.cfg, 'HOST-TOKEN', self.state, self.api, self.popen)
        return run

    def test_job_disk_carries_the_job_and_nothing_stays(self):
        run = self.run_job()
        disk = self.disks[0]
        self.assertEqual(disk[:12], b'desu-ci-job/')
        self.assertEqual(len(disk) % 2**20, 0)
        with tarfile.open(fileobj=io.BytesIO(disk)) as tar:
            names = tar.getnames()
            self.assertEqual(tar.extractfile('desu-ci-job/address').read(), b'10.203.1')
            self.assertEqual(tar.extractfile('desu-ci-job/jit').read(), b'SHORT-LIVED-JIT')
            self.assertEqual(tar.extractfile('desu-ci-job/runner.tar.gz').read(), b'RUNNER')
            self.assertEqual(tar.extractfile('desu-ci-job/run.sh').read(), b'RUN')
        self.assertEqual(names[0], 'desu-ci-job')
        self.assertEqual(list(self.state.iterdir()), [])
        self.assertEqual(self.calls[-1][1:3], ('DELETE', '/42'))
        # The overlay keeps the golden disk's size.
        self.assertFalse(run.call_args.args[0][-1].endswith('G'))

    def test_guest_is_sandboxed_on_its_tap_with_its_own_job_disk(self):
        self.run_job()
        command = self.popen.call_args.args[0]
        joined = ' '.join(command)
        self.assertNotIn('HOST-TOKEN', joined)
        self.assertNotIn('SHORT-LIVED-JIT', joined)
        self.assertEqual(command[1], '-nodefaults')
        self.assertIn('on,obsolete=deny,elevateprivileges=deny,spawn=deny,resourcecontrol=deny', command)
        self.assertIn('tap,id=net0,ifname=ci-tap1,script=no,downscript=no', command)
        self.assertTrue(any(x.startswith('id=job,') and str(self.state) in x for x in command))
        self.assertTrue(any(x.startswith('id=opencore,') and 'snapshot=on' in x for x in command))
        self.assertFalse(any('hostfwd' in x or 'vnc' in x or 'qmp' in x for x in command))
