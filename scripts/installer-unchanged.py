#!/usr/bin/env python3
"""Exit zero only when replacing the app leaves the installer inputs unchanged."""
from pathlib import Path
import hashlib
import json
import os
import stat
import subprocess
import sys

ROOT = Path(__file__).resolve().parent


def snapshot(app):
    contents = Path(app) / 'Contents'
    result = {}
    # Include all privileged code and its configuration/resources, including additions.
    for relative in ('Library/PrivilegedHelperTools', 'Library/LaunchDaemons', 'Resources/Isotopes'):
        root = contents / relative
        if not root.is_dir() or root.is_symlink():
            raise ValueError(f'Missing or redirected installer input: {root}')
        for path in [root, *sorted(root.rglob('*'))]:
            mode = path.lstat().st_mode
            key = str(path.relative_to(contents))
            if stat.S_ISLNK(mode):
                value = ('link', os.readlink(path))
            elif stat.S_ISDIR(mode):
                value = ('directory',)
            elif stat.S_ISREG(mode):
                if relative == 'Library/PrivilegedHelperTools':
                    value = ('code', subprocess.check_output(
                        ['bash', str(ROOT / 'signed-code-identity.sh'), str(path)]))
                else:
                    with path.open('rb') as file:
                        digest = hashlib.sha256()
                        for chunk in iter(lambda: file.read(1024 * 1024), b''):
                            digest.update(chunk)
                        value = ('file', digest.digest())
            else:
                raise ValueError(f'Unexpected installer input: {path}')
            result[key] = (stat.S_IMODE(mode), value)
    return result


def fingerprint(app):
    digest = hashlib.sha256()
    for path, (mode, value) in sorted(snapshot(app).items()):
        kind, *content = value
        parts = [item.hex() if isinstance(item, bytes) else item for item in content]
        digest.update(json.dumps([path, mode, kind, parts]).encode() + b'\n')
    return digest.hexdigest()


if __name__ == '__main__':
    try:
        if len(sys.argv) == 2:
            print(fingerprint(sys.argv[1]))
            sys.exit(0)
        sys.exit(0 if snapshot(sys.argv[1]) == snapshot(sys.argv[2]) else 1)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f'Cannot establish unchanged installer: {error}', file=sys.stderr)
        sys.exit(1)
