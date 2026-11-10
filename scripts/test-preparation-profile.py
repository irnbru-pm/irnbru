#!/usr/bin/env python3
"""Exercise the exact shipped sandbox profile without privileged account setup."""
import pathlib
import shutil
import subprocess
import sys
import tempfile

root = pathlib.Path(__file__).resolve().parent.parent
with tempfile.TemporaryDirectory(prefix='irnbru-profile-', dir='/private/tmp') as temporary:
    stage = pathlib.Path(temporary)
    job = stage / 'job'
    job.mkdir()
    sentinel = stage / 'sentinel'
    sentinel.write_text('sentinel')
    shutil.copyfile('/usr/bin/true', job / 'tool')
    source = (root / 'Vendor/irnbru/bru/src/preparation_sandbox.rs').read_text()
    profile = source.split('r#"', 1)[1].split('"#', 1)[0].replace('{path}', str(job))
    profile_path = stage / 'profile'
    profile_path.write_text(profile)
    # Enter after interpreter initialization, as the Rust worker does. This tests
    # sandbox policy, not the separate identity/launch/approval boundary.
    program = r'''
import ctypes, os, sys, subprocess, socket, encodings.idna
profile = open(sys.argv[1], 'rb').read(); job = sys.argv[2]; sentinel = sys.argv[3]
assert open(sentinel).read() == 'sentinel'
lib = ctypes.CDLL('/usr/lib/libsandbox.dylib'); error = ctypes.c_char_p()
assert lib.sandbox_init(profile, 0, ctypes.byref(error)) == 0, error.value
with open(job + '/allowed', 'w') as output: output.write('allowed')
for flags in [os.O_RDONLY, os.O_WRONLY]:
    try: fd = os.open(sentinel, flags)
    except PermissionError: pass
    else: os.close(fd); raise AssertionError('outside access allowed')
try: subprocess.run(['/usr/bin/true'], check=True)
except PermissionError: pass
else: raise AssertionError('arbitrary execution allowed')
subprocess.run(['/usr/bin/codesign', '--force', '--sign', '-', job + '/tool'], check=True)
subprocess.run(['/usr/bin/codesign', '--verify', '--strict', job + '/tool'], check=True)
if '--network' in sys.argv:
    with socket.create_connection(('formulae.brew.sh', 443), timeout=10): pass
    print('PASS: system DNS and outbound HTTPS connection work.')
print('PASS: job writes and signing work; unrelated reads, writes and execution are denied.')
'''
    subprocess.run([sys.executable, '-c', program, str(profile_path), str(job), str(sentinel), *sys.argv[1:]], check=True)
    assert sentinel.read_text() == 'sentinel'
