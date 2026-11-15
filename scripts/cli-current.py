#!/usr/bin/env python3
"""Read-only preflight; a miss falls through to the existing privileged installer."""
import hashlib
import os
from pathlib import Path
import stat
import subprocess
import sys


def protected(path, directory=False, mode=None):
    info = path.lstat()
    if info.st_uid != 0 or info.st_mode & 0o022: return False
    if not (stat.S_ISDIR(info.st_mode) if directory else stat.S_ISREG(info.st_mode)): return False
    if mode is not None and stat.S_IMODE(info.st_mode) != mode: return False
    return '+' not in subprocess.check_output(['/bin/ls', '-lde', str(path)], text=True).split()[0]


def current(source=Path('/Applications/IrnBru.app/Contents/MacOS/bru'), prefix=Path('/opt/bru'), path_file=Path('/private/etc/paths.d/bru')):
    for root in [prefix / 'bin', prefix / 'pkg' / 'bru', path_file.parent]:
        for path in [root, *root.parents]:
            if not protected(path, directory=True): return False
    digest = hashlib.sha256(source.read_bytes()).hexdigest()
    generation = prefix / 'pkg' / 'bru' / digest
    if os.readlink(prefix / 'bin/bru') != f'../pkg/bru/{digest}/bru': return False
    artifact = generation / 'bru'
    if not protected(generation, directory=True) or not protected(artifact, mode=0o555): return False
    if hashlib.sha256(artifact.read_bytes()).hexdigest() != digest: return False
    if not protected(path_file) or path_file.read_bytes() != b'/opt/bru/bin\n': return False
    requirement = '=identifier "dev.mxcl.irnbru.bru" and anchor apple generic and certificate leaf[subject.OU] = "ZU76A67LGU" and ! entitlement["com.apple.security.get-task-allow"] exists'
    subprocess.run(['/usr/bin/codesign', '--verify', '--strict', '-R', requirement, str(artifact)], check=True, stderr=subprocess.DEVNULL)
    return True


if __name__ == '__main__':
    try:
        sys.exit(0 if current() else 1)
    except (OSError, ValueError, subprocess.CalledProcessError):
        sys.exit(1)
