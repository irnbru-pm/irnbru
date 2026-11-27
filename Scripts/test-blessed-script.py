#!/usr/bin/env python3
"""Signed-app smoke test. Approve its empty-capability Blessing/revocation reviews in IrnBru."""
import os
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parent.parent
cli = root / 'build/bin/bru'
env = os.environ | {'PATH': str(cli.parent) + ':/usr/bin:/bin'}
body = '''
# --- irnbru
# capabilities: {}
# ---
if [ -z "${BRU_RUN:-}" ] && command -v bru >/dev/null 2>&1; then
  exec bru run "$0" "$@"
fi
printf 'BRU_RUN=%s AV_RUN=%s\\n' "${BRU_RUN:-unset}" "${AV_RUN:-unset}"
printf 'arg=<%s>\\n' "$@"
'''
expected = 'BRU_RUN=1 AV_RUN=1\narg=<two words>\narg=<$(false)>\n'

def run(*args, status=0):
    result = subprocess.run(list(map(str, args)), env=env, text=True, capture_output=True, timeout=300)
    assert result.returncode == status, (args, result.returncode, result.stdout, result.stderr)
    return result

with tempfile.TemporaryDirectory(prefix='irnbru-script-test-') as directory:
    script = Path(directory) / 'script.sh'
    for flag in ['-e', '--endorse-launcher']:
        assert 'could not be opened securely' in run(cli, 'bless', flag, script, status=1).stderr
    script.write_text('#!/bin/sh\n' + body)
    script.chmod(0o700)
    assert 'not blessed' in run(cli, 'run', script, status=1).stderr
    print('Approve the empty-capability test Blessing.', flush=True)
    assert run(cli, 'bless', script).stdout.strip() == 'blessed'
    assert run(cli, 'bless', script).stdout.strip() == 'already blessed'
    assert run(cli, 'run', script, 'two words', '$(false)').stdout == expected
    assert run(script, 'two words', '$(false)').stdout == expected
    print('Direct execution and optional re-exec passed.', flush=True)
    original = script.read_text()
    try:
        script.write_text(original + '\nprintf changed\n')
        assert 'changed' in run(cli, 'run', script, status=1).stderr
    finally:
        script.write_text(original)
    print('Changed-script rejection passed. Review the native-shebang change.', flush=True)
    script.write_text(f'#!{cli} run -- /bin/sh\n' + body)
    assert run(cli, 'bless', script).stdout.strip() == 'blessed'
    assert run(script, 'two words', '$(false)').stdout == expected
    print('Native bru shebang passed. Approve test Blessing revocation.', flush=True)
    assert run(cli, 'unbless', script).stdout.strip() == 'revoked'
    assert 'not blessed' in run(cli, 'run', script, status=1).stderr
    print('Revocation passed; test Blessing removed.', flush=True)
