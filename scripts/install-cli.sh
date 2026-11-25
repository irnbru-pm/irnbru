#!/bin/bash
# Use the same privileged installer as application startup.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
if [[ $# != 0 ]]; then echo 'Usage: scripts/install-cli.sh' >&2; exit 64; fi
if [[ $EUID != 0 ]] && /usr/bin/python3 -I "$(dirname "$0")/cli-current.py"; then
    echo 'Installed bru is current.'
    exit 0
fi
if [[ $EUID != 0 ]]; then exec sudo /bin/bash "$0"; fi
/usr/bin/python3 -I - <<'PY'
import os, pathlib, stat, subprocess, tempfile
os.umask(0o022)

def directory(path):
    if path.is_symlink(): raise SystemExit(f'Refusing symlink directory: {path}')
    if not path.exists(): path.mkdir(mode=0o755)
    info = path.stat()
    mode = subprocess.check_output(['/bin/ls', '-lde', str(path)], text=True).split()[0]
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != 0 or info.st_mode & 0o022 or '+' in mode:
        raise SystemExit(f'Refusing writable or unexpected directory: {path}')

for path in ['/private', '/private/etc', '/private/etc/paths.d']:
    directory(pathlib.Path(path))
path_file = pathlib.Path('/private/etc/paths.d/bru')
if path_file.is_symlink(): raise SystemExit('Refusing symlink paths.d/bru')
if path_file.exists():
    info = path_file.stat()
    if not stat.S_ISREG(info.st_mode) or info.st_uid != 0 or info.st_mode & 0o022 or path_file.read_bytes() != b'/opt/bru/bin\n':
        raise SystemExit('Refusing unrelated paths.d/bru')
# The app can be user-owned. Verify and execute a private snapshot of the helper.
helper = pathlib.Path('/Applications/IrnBru.app/Contents/Library/PrivilegedHelperTools/IrnBruInstaller')
requirement = '=identifier "dev.mxcl.irnbru.installer" and anchor apple generic and certificate leaf[subject.OU] = "ZU76A67LGU" and ! entitlement["com.apple.security.get-task-allow"] exists'
with tempfile.TemporaryDirectory(prefix='bru-installer-', dir='/private/tmp') as stage:
    executable = pathlib.Path(stage)/'IrnBruInstaller'
    with os.fdopen(os.open(helper, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW), 'rb') as source:
        info = os.fstat(source.fileno())
        if not stat.S_ISREG(info.st_mode) or not 0 < info.st_size <= 64 * 1024 * 1024:
            raise SystemExit('Invalid bundled installer')
        data = source.read(info.st_size + 1)
        if len(data) != info.st_size: raise SystemExit('Bundled installer changed during setup')
        executable.write_bytes(data)
    executable.chmod(0o500)
    subprocess.run(['/usr/bin/codesign', '--verify', '--strict', '--all-architectures', '-R', requirement, str(executable)], check=True)
    subprocess.run([str(executable), '--install-cli'], cwd=stage, env={'PATH': '/usr/bin:/bin:/usr/sbin:/sbin'}, check=True, timeout=60)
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
