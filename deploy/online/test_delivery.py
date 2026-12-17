"""Run with the delivery venv: python -m unittest test_delivery."""
import io
import tarfile
import tempfile
import unittest
from pathlib import Path

from receive import authorize, unpack, REPO, REF


class DeliveryTest(unittest.TestCase):
    def setUp(self):
        self.claims = dict(repository=REPO, repository_id='1421990642', repository_owner_id='160692915',
                           ref=REF, event_name='workflow_dispatch', actor_id='12', run_id='2', run_attempt='1',
                           workflow_ref=f'{REPO}/.github/workflows/production.yml@{REF}',
                           sha='a'*40, workflow_sha='a'*40)

    def test_approval_is_bound_to_repo_workflow_actor_event_branch_and_revision(self):
        self.assertEqual('a'*40, authorize('publish', self.claims, ['12']))
        for key, value in dict(actor_id='13', ref='refs/heads/topic', event_name='push', repository_id='3',
                               run_attempt='2', workflow_ref='other', sha='b'*40).items():
            with self.subTest(key=key), self.assertRaises(ValueError):
                authorize('publish', {**self.claims, key:value}, ['12'])

    def test_test_push_cannot_publish(self):
        push = dict(self.claims, event_name='push', workflow_ref=f'{REPO}/.github/workflows/check.yml@{REF}')
        self.assertEqual('a'*40, authorize('test', push, []))
        with self.assertRaises(ValueError):
            authorize('publish', push, ['12'])

    def test_rejects_paths_links_and_host_code(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp)
            for name in ('dist/../../outside', 'dist/link', '.env', 'scripts/payload.py'):
                with tarfile.open(path / 'bundle', 'w:xz') as tar:
                    info = tarfile.TarInfo(name)
                    if name == 'dist/link':
                        info.type = tarfile.SYMTYPE
                        info.linkname = '/tmp'
                    tar.addfile(info, io.BytesIO())
                with self.assertRaisesRegex(ValueError, 'Invalid archive entry|Unexpected file'):
                    unpack(path / 'bundle', path, 'a'*40, {})


if __name__ == '__main__':
    unittest.main()
