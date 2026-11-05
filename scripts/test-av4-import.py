#!/usr/bin/env python3
"""Exercise the import receiver with synthetic values; never opens Keychain."""
import json
import subprocess
import sys

receiver = sys.argv[1]
def run(access, secret):
    return subprocess.run([
        '/bin/bash', '-c',
        'exec "$1" --receive-av4-aws 3< <(printf %s "$2") 4< <(printf %s "$3")',
        'av5-import-test', receiver, access, secret,
    ], capture_output=True, timeout=10)

result = run('TEST-ACCESS', 'test-secret')
assert result.returncode == 0 and not result.stderr
value = json.loads(result.stdout)
assert 'TEST-ACCESS' in value.values() and 'test-secret' in value.values()
for access, secret in [('', 'test'), ('test', ''), ('x' * 16385, 'test'), ('test', 'x' * 16385)]:
    result = run(access, secret)
    assert result.returncode != 0 and not result.stdout
print('PASS: receiver transfers a complete pair; rejects missing and oversized values without output')
