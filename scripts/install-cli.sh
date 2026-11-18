#!/bin/bash
# Link the bundled client; package publication still belongs to the helper.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
if [[ $# != 0 ]]; then echo 'Usage: scripts/install-cli.sh' >&2; exit 64; fi
if python3 "$(dirname "$0")/cli-current.py"; then
    echo 'Installed bru is current.'
    exit 0
fi
if [[ $EUID != 0 ]]; then exec sudo /bin/bash "$0"; fi
python3 - <<'PY'
import os, pathlib, stat, subprocess, tempfile
os.umask(0o022)

def directory(path):
    if path.is_symlink(): raise SystemExit(f'Refusing symlink directory: {path}')
    if not path.exists(): path.mkdir(mode=0o755)
    info = path.stat()
    mode = subprocess.check_output(['/bin/ls', '-lde', str(path)], text=True).split()[0]
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != 0 or info.st_mode & 0o022 or '+' in mode:
        raise SystemExit(f'Refusing writable or unexpected directory: {path}')

prefix = pathlib.Path('/opt/bru')
for path in ['/opt', '/opt/bru', '/opt/bru/bin', '/private', '/private/etc', '/private/etc/paths.d']:
    directory(pathlib.Path(path))
source = pathlib.Path('/Applications/IrnBru.app/Contents/MacOS/bru')
link = prefix/'bin/bru'
if link.is_symlink():
    target = os.readlink(link)
    # Migrate only known CLI links; leave old generations for running processes.
    stem = next((p for p in ('../pkg/bru/', '../cli/') if target.startswith(p)), None)
    digest = target[len(stem):-4] if stem and target.endswith('/bru') else ''
    if target != str(source) and (len(digest) != 64 or any(c not in '0123456789abcdef' for c in digest)):
        raise SystemExit(f'Refusing unrelated command link: {link}')
elif link.exists(): raise SystemExit(f'Refusing existing command: {link}')
path_file = pathlib.Path('/private/etc/paths.d/bru')
if path_file.is_symlink(): raise SystemExit('Refusing symlink paths.d/bru')
if path_file.exists():
    info = path_file.stat()
    if not stat.S_ISREG(info.st_mode) or info.st_uid != 0 or info.st_mode & 0o022 or path_file.read_bytes() != b'/opt/bru/bin\n':
        raise SystemExit('Refusing unrelated paths.d/bru')
requirement = '=identifier "dev.mxcl.irnbru.bru" and anchor apple generic and certificate leaf[subject.OU] = "ZU76A67LGU" and ! entitlement["com.apple.security.get-task-allow"] exists'
subprocess.run(['/usr/bin/codesign', '--verify', '--strict', '-R', requirement, str(source)], check=True)
# shortcut: moving the app breaks this link; add discovery only if relocation is supported.
with tempfile.TemporaryDirectory(prefix='.cli-', dir=prefix/'bin') as stage:
    temporary_link = pathlib.Path(stage)/'command'
    temporary_link.symlink_to(source)
    os.replace(temporary_link, link)
fd, temp = tempfile.mkstemp(prefix='.bru-', dir=path_file.parent)
try:
    with os.fdopen(fd, 'wb') as output:
        output.write(b'/opt/bru/bin\n')
        os.fchmod(output.fileno(), 0o644)
    os.replace(temp, path_file)
finally:
    if os.path.exists(temp): os.unlink(temp)
print('Installed /opt/bru/bin/bru and /etc/paths.d/bru.')
print('Open a new login shell, or run /opt/bru/bin/bru --help.')
PY
