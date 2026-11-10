#!/bin/bash
# Explicit development reset; not the product's uninstall/cleanup mechanism.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
if [[ $# != 1 || $1 != --apply ]]; then
    echo 'Development reset: deletes /opt/irnbru and /opt/av/av5 only.'
    echo 'Leaves /opt/bru, AV4, Keychain credentials and policy untouched.'
    echo 'First quit AV5 from its menu bar and stop commands using either prefix.'
    echo 'Then run: sudo bash scripts/reset-irnbru-prefix.sh --apply'
    exit 0
fi
if [[ $EUID != 0 ]]; then echo 'Run this reset with sudo.' >&2; exit 1; fi
if pgrep -x AV5 >/dev/null || pgrep -x AV5Helper >/dev/null; then
    echo 'Quit Automic Vault 5 using its menu-bar Quit action before resetting.' >&2
    exit 1
fi
# Refuse redirected ancestors or a prefix that is itself a symlink/mount point.
for path in /opt /opt/av /opt/irnbru /opt/av/av5; do
    if [[ -L $path ]]; then echo "Refusing symlink: $path" >&2; exit 1; fi
    if [[ -e $path && ! -d $path ]]; then echo "Not a directory: $path" >&2; exit 1; fi
    if [[ -d $path && $(stat -f %u "$path") != 0 ]]; then
        echo "Refusing non-root-owned directory: $path" >&2; exit 1
    fi
done
for service in com.automicvault.av5.installer com.automicvault.av5.irnbru-installer; do
    if launchctl print "system/$service" >/dev/null 2>&1; then
        launchctl bootout "system/$service"
    fi
done
if pgrep -x AV5Installer >/dev/null; then
    echo 'Installer has not stopped; wait and rerun this script.' >&2; exit 1
fi
# No directory device boundary may be crossed during deletion (including nested mounts).
python3 - <<'PY'
import os, pathlib, stat, subprocess
for name in ['/opt/irnbru', '/opt/av/av5']:
    root = pathlib.Path(name)
    if not root.exists(): continue
    if root.stat().st_dev != root.parent.stat().st_dev:
        raise SystemExit(f'Refusing mounted prefix: {root}')
    def fail(error): raise error
    for parent, dirs, _ in os.walk(root, followlinks=False, onerror=fail):
        for directory in dirs:
            path = pathlib.Path(parent)/directory
            info = path.lstat()
            if stat.S_ISDIR(info.st_mode) and info.st_dev != root.stat().st_dev:
                raise SystemExit(f'Refusing nested mount: {path}')
    result = subprocess.run(['/usr/sbin/lsof', '-t', '+D', str(root)], capture_output=True, text=True)
    if result.returncode not in (0, 1) or result.stderr:
        raise SystemExit(f'Cannot check open files under {root}: {result.stderr.strip()}')
    if result.stdout.strip():
        raise SystemExit(f'Stop processes using {root} first (PIDs: {result.stdout.split()})')
PY
# This is operator-controlled maintenance: do not launch tools during the reset.
# An open-file scan cannot prevent a concurrent direct launch.
rm -rf -- /opt/irnbru /opt/av/av5
install -d -o root -g wheel -m 755 /opt/irnbru
printf '%s\n' 'Reset complete. Open the new app, Enable / Update Installer, then reinstall jq and gh.'
