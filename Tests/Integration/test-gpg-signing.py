#!/usr/bin/env python3
"""Exercise a signed staged app with the disposable test-gpg-fixture.sh seed.
Run in a disposable guest. Approve the fixture key if prompted.
"""
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile

root = pathlib.Path(__file__).resolve().parents[2]
contents = pathlib.Path(sys.argv[1]).resolve() / 'Contents'
helper_bin = contents / 'Library/LoginItems/IrnBru Helper.app/Contents/MacOS'
adapter = contents / 'MacOS/bru-gpg'
for legacy in ['av', 'av-gpg', 'bru-gpg']:
    assert not os.path.lexists(helper_bin / legacy), f'Unexpected legacy helper command: {legacy}'
with tempfile.TemporaryDirectory(prefix='irnbru-gpg-test.') as temporary:
    home = pathlib.Path(temporary) / 'gnupg'
    home.mkdir(mode=0o700)
    subprocess.run(['gpg', '--homedir', str(home), '--import', str(root / 'Build/gpg-fixture/public.asc')], check=True)
    listing = subprocess.check_output(['gpg', '--homedir', str(home), '--with-colons', '--list-keys'], text=True)
    fingerprint = next(row.split(':')[9] for row in listing.splitlines() if row.startswith('fpr:'))
    repo = pathlib.Path(temporary) / 'repo'
    subprocess.run(['git', 'init', '-q', str(repo)], check=True)
    subprocess.run(['git', '-C', str(repo), '-c', 'user.name=IrnBru Test', '-c', 'user.email=irnbru@example.invalid',
                    '-c', 'gpg.format=openpgp', '-c', 'gpg.program=' + str(adapter), '-c', f'user.signingkey={fingerprint}',
                    'commit', '--allow-empty', '-S', '-m', 'IrnBru signing integration test'], check=True)
    subprocess.run(['git', '-C', str(repo), '-c', 'gpg.program=gpg', 'verify-commit', 'HEAD'],
                   env={**os.environ, 'GNUPGHOME': str(home)}, check=True)
    copied = pathlib.Path(temporary) / 'bru-gpg'
    shutil.copy2(adapter, copied)
    result = subprocess.run([str(copied), '-bsau', fingerprint], input=b'wrong-path probe', capture_output=True, timeout=15)
    assert result.returncode != 0 and not result.stdout, 'Out-of-bundle client must not receive a signature'
    print('Git signature independently verified; out-of-bundle client rejected.')
