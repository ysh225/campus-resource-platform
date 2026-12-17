"""Restricted SSH entry point installed on the host, outside uploaded releases."""
import fcntl
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

import jwt

ROOT = Path('/opt/campus')
ISSUER = 'https://token.actions.githubusercontent.com'
REPO = 'ysh225/campus-resource-platform'
REF = 'refs/heads/develop'
JARS = {name + '.jar' for name in ('bootstrap', 'platform', 'seat', 'approval', 'repair')}


def require(valid, reason):
    if not valid:
        raise ValueError(reason)


def authorize(mode, claims, reviewers):
    require(mode in ('test', 'preview', 'publish'), 'Unknown operation')
    test = mode == 'test'
    workflow = 'check.yml' if test else 'production.yml'
    expected = dict(repository=REPO, repository_id='1421990642', repository_owner_id='160692915',
                    ref=REF, event_name='push' if test else 'workflow_dispatch',
                    workflow_ref=f'{REPO}/.github/workflows/{workflow}@{REF}')
    for key, value in expected.items():
        require(claims.get(key) == value, 'Unexpected ' + key)
    sha = claims['sha']
    require(re.fullmatch('[a-f0-9]{40}', sha) and claims['workflow_sha'] == sha, 'Unexpected revision')
    require(str(claims['run_id']).isdigit() and str(claims['run_attempt']).isdigit(), 'Invalid run')
    if not test:
        require(str(claims['run_attempt']) == '1', 'Approval must be a fresh dispatch')
        require(str(claims['actor_id']) in reviewers, 'Approver is not authorized')
    return sha


def authenticate(mode, token):
    keys = jwt.PyJWKClient(ISSUER + '/.well-known/jwks', timeout=15)
    key = keys.get_signing_key_from_jwt(token).key
    return jwt.decode(token, key, algorithms=['RS256'], audience='campus-' + mode, issuer=ISSUER,
                      options={'require': ['exp', 'iat', 'nbf', 'actor', 'actor_id']})


def unpack(archive, dest, sha, trusted):
    # Never extract links, special files, .env or additional host-side code.
    seen = set()
    remaining = 350 * 1024 * 1024
    with tarfile.open(archive, 'r:xz') as tar:
        for entry in tar:
            name = entry.name.removeprefix('./')
            if entry.isdir():
                continue
            path = Path(name)
            require(entry.isfile() and not path.is_absolute() and '..' not in path.parts
                    and str(path) == name and name not in seen, 'Invalid archive entry')
            require(name in trusted or name in JARS or name in ('version.json', 'SHA256SUMS')
                    or re.fullmatch(r'dist/[a-zA-Z0-9._/-]+', name), 'Unexpected file ' + name)
            remaining -= entry.size
            require(remaining >= 0 and len(seen) < 2000, 'Archive too large')
            seen.add(name)
            target = dest / name
            target.parent.mkdir(exist_ok=True, parents=True, mode=0o755)
            with tar.extractfile(entry) as src, target.open('xb') as out:
                shutil.copyfileobj(src, out)
            target.chmod(0o644)
    require((set(trusted) | JARS | {'version.json', 'dist/index.html', 'SHA256SUMS'}) <= seen,
            'Incomplete release')
    require(json.loads((dest / 'version.json').read_text())['commit'] == sha, 'Wrong release')
    hashes = {}
    for name in sorted(seen - {'SHA256SUMS'}):
        with (dest / name).open('rb') as stream:
            hashes[name] = hashlib.file_digest(stream, 'sha256').hexdigest()
        if name in trusted:
            require(hashes[name] == trusted[name], 'Host review required for ' + name)
    lines = [f'{digest}  ./{name}' for name, digest in hashes.items()]
    require(sorted((dest / 'SHA256SUMS').read_text().splitlines()) == sorted(lines), 'Checksum mismatch')
    (dest / 'SHA256SUMS').write_text('\n'.join(lines) + '\n')


def stage(stream, sha):
    release = ROOT / 'releases' / sha
    trusted = json.loads((ROOT / 'ops/trusted.json').read_text())
    with tempfile.TemporaryDirectory(dir=ROOT / 'releases') as tmp:
        archive = Path(tmp) / 'upload'
        with archive.open('wb') as output:
            while chunk := stream.read(1024 * 1024):
                require(output.tell() + len(chunk) <= 220 * 1024 * 1024, 'Upload too large')
                output.write(chunk)
        if release.exists():
            require((ROOT / 'shared/test' / (sha + '.uploaded')).exists(), 'Existing manual release')
            print('Rechecking previously uploaded release')
            return
        dest = Path(tmp) / 'release'
        dest.mkdir()
        unpack(archive, dest, sha, trusted)
        dest.rename(release)
        (ROOT / 'shared/test' / (sha + '.uploaded')).touch()


def deploy(mode, sha, run):
    test = ROOT / 'shared/test'
    prod = ROOT / 'shared/prod'
    command = str(ROOT / 'ops/campus')
    if mode == 'test':
        last = test / 'last-run'
        require(not last.exists() or int(last.read_text()) <= run, 'Newer test run already deployed')
        stage(sys.stdin.buffer, sha)
        subprocess.run([command, 'test', 'verify', sha], check=True)
        last.write_text(str(run))
        public = Path('/var/www/campus')
        shutil.copyfile(ROOT / 'releases' / sha / 'version.json', public / 'test.next')
        (public / 'test.next').chmod(0o644)
        (public / 'test.next').replace(public / 'test.json')
        return
    require((test / 'current').read_text().strip() == sha and (test / (sha + '.passed')).is_file(),
            'Only the current verified test release can be promoted')
    subprocess.run([command, 'test', 'status'], check=True)
    if mode == 'preview' or (prod / 'current').read_text().strip() == sha:
        subprocess.run([command, 'prod', 'status'], check=True)
        return
    subprocess.run([command, 'prod', 'publish', sha, '--approve-' + sha], check=True)


def main():
    os.umask(0o022)
    mode = sys.stdin.buffer.readline(16).decode().strip()
    token = sys.stdin.buffer.readline(16384).decode().strip()
    claims = authenticate(mode, token)
    sha = authorize(mode, claims, (ROOT / 'ops/reviewers').read_text().split())
    run = int(claims['run_id'])
    with (ROOT / 'actions.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        receipt = ROOT / 'shared' / f"run-{run}-{claims['run_attempt']}"
        with receipt.open('x') as log:
            log.write(f"{mode} {sha} {claims['actor']} {claims['actor_id']} {claims['iat']}\n")
            log.flush()
            deploy(mode, sha, run)
            log.write('success\n')
    print(mode, sha, 'verified')


if __name__ == '__main__':
    main()
