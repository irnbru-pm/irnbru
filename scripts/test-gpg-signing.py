#!/usr/bin/env python3
"""Exercise a signed staged app with the disposable test-gpg-fixture.sh seed.
Does not configure Git globally. The fixture's Allow Signing policy must be active.
"""
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile

root = pathlib.Path(__file__).resolve().parent.parent
adapter = pathlib.Path(sys.argv[1]).resolve() / 'Contents/Library/LoginItems/Automic Vault 5 Helper.app/Contents/MacOS/av-gpg'
with tempfile.TemporaryDirectory(prefix='av5-gpg-test.') as temporary:
    repo = pathlib.Path(temporary) / 'repo'
    subprocess.run(['git', 'init', '-q', str(repo)], check=True)
    subprocess.run(['git', '-C', str(repo), '-c', 'user.name=AV5 Test', '-c', 'user.email=av5@example.invalid',
                    '-c', 'gpg.format=openpgp', '-c', 'gpg.program=' + str(adapter), '-c', 'user.signingkey=AV5',
                    'commit', '--allow-empty', '-S', '-m', 'AV5 signing integration test'], check=True, timeout=320)
    home = pathlib.Path(temporary) / 'gnupg'
    home.mkdir(mode=0o700)
    subprocess.run(['gpg', '--homedir', str(home), '--import', str(root / 'build/gpg-fixture/public.asc')], check=True)
    subprocess.run(['git', '-C', str(repo), '-c', 'gpg.program=gpg', 'verify-commit', 'HEAD'],
                   env={**os.environ, 'GNUPGHOME': str(home)}, check=True)
    copied = pathlib.Path(temporary) / 'av-gpg'
    shutil.copy2(adapter, copied)
    result = subprocess.run([str(copied), '-bsau', 'AV5'], input=b'wrong-path probe', capture_output=True, timeout=15)
    assert result.returncode != 0 and not result.stdout, 'Out-of-bundle client must not receive a signature'
    print('Git signature independently verified; out-of-bundle client rejected.')
