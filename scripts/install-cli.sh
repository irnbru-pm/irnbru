#!/bin/bash
# Install the signed client only; package publication still belongs to the helper.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
if [[ $# != 0 ]]; then echo 'Usage: scripts/install-cli.sh' >&2; exit 64; fi
if python3 "$(dirname "$0")/cli-current.py"; then
    echo 'Installed bru is current.'
    exit 0
fi
if [[ $EUID != 0 ]]; then exec sudo /bin/bash "$0"; fi
python3 - <<'PY'
import hashlib, os, pathlib, stat, subprocess, tempfile
os.umask(0o022)

def directory(path):
    if path.is_symlink(): raise SystemExit(f'Refusing symlink directory: {path}')
    if not path.exists(): path.mkdir(mode=0o755)
    info = path.stat()
    mode = subprocess.check_output(['/bin/ls', '-lde', str(path)], text=True).split()[0]
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != 0 or info.st_mode & 0o022 or '+' in mode:
        raise SystemExit(f'Refusing writable or unexpected directory: {path}')

prefix = pathlib.Path('/opt/bru')
for path in ['/opt', '/opt/bru', '/opt/bru/bin', '/opt/bru/pkg', '/opt/bru/pkg/bru', '/private', '/private/etc', '/private/etc/paths.d']:
    directory(pathlib.Path(path))
link = prefix/'bin/bru'
if link.is_symlink():
    target = os.readlink(link)
    # Accept the exact old bootstrap link for migration, but copy and verify the
    # app's signed client afresh; never adopt bytes from the old generation.
    stem = next((p for p in ('../pkg/bru/', '../cli/') if target.startswith(p)), None)
    digest = target[len(stem):-4] if stem and target.endswith('/bru') else ''
    if len(digest) != 64 or any(c not in '0123456789abcdef' for c in digest):
        raise SystemExit(f'Refusing unrelated command link: {link}')
elif link.exists(): raise SystemExit(f'Refusing existing command: {link}')
path_file = pathlib.Path('/private/etc/paths.d/bru')
if path_file.is_symlink(): raise SystemExit('Refusing symlink paths.d/bru')
if path_file.exists():
    info = path_file.stat()
    if not stat.S_ISREG(info.st_mode) or info.st_uid != 0 or info.st_mode & 0o022 or path_file.read_bytes() != b'/opt/bru/bin\n':
        raise SystemExit('Refusing unrelated paths.d/bru')
source = pathlib.Path('/Applications/IrnBru.app/Contents/MacOS/bru')
requirement = '=identifier "dev.mxcl.irnbru.bru" and anchor apple generic and certificate leaf[subject.OU] = "ZU76A67LGU" and ! entitlement["com.apple.security.get-task-allow"] exists'
with tempfile.TemporaryDirectory(prefix='.cli-', dir=prefix/'pkg/bru') as stage:
    stage = pathlib.Path(stage)
    prepared = stage/'generation'
    prepared.mkdir(mode=0o755)
    artifact = prepared/'bru'
    # Validate the protected copy, not a mutable source path before copying.
    with os.fdopen(os.open(source, os.O_RDONLY | os.O_NONBLOCK), 'rb') as src, artifact.open('xb') as dst:
        if not stat.S_ISREG(os.fstat(src.fileno()).st_mode): raise SystemExit('CLI artifact is not a regular file')
        if os.fstat(src.fileno()).st_size > 64 * 1024 * 1024: raise SystemExit('CLI artifact is too large')
        contents = src.read(64 * 1024 * 1024 + 1)
        if len(contents) > 64 * 1024 * 1024: raise SystemExit('CLI artifact is too large')
        dst.write(contents)
    artifact.chmod(0o555)
    subprocess.run(['/usr/bin/codesign', '--verify', '--strict', '-R', requirement, str(artifact)], check=True)
    digest = hashlib.sha256(artifact.read_bytes()).hexdigest()
    generation = prefix/'pkg/bru'/digest
    if generation.exists() or generation.is_symlink():
        directory(generation)
        existing = generation/'bru'
        info = existing.lstat()
        mode = subprocess.check_output(['/bin/ls', '-lde', str(existing)], text=True).split()[0]
        if '+' in mode or not stat.S_ISREG(info.st_mode) or info.st_uid != 0 or stat.S_IMODE(info.st_mode) != 0o555 or hashlib.sha256(existing.read_bytes()).hexdigest() != digest:
            raise SystemExit('Existing CLI generation failed verification')
    else:
        os.rename(prepared, generation)
    temporary_link = stage/'command'
    temporary_link.symlink_to(f'../pkg/bru/{digest}/bru')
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
