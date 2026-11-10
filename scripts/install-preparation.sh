#!/bin/bash
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
[[ $# == 0 ]] || { echo 'Usage: scripts/install-preparation.sh' >&2; exit 64; }
if [[ $EUID != 0 ]]; then exec sudo /bin/bash "$0"; fi
python3 - <<'PY'
import pwd, grp, subprocess
name = '_irnbru_prepare'
def ds(*args): subprocess.run(['/usr/bin/dscl', '.', *args], check=True)
try:
    account = pwd.getpwnam(name)
except KeyError:
    try:
        grp.getgrnam(name)
        raise SystemExit('Existing preparation group without account; inspect it before proceeding.')
    except KeyError:
        pass
    used = {x.pw_uid for x in pwd.getpwall()} | {x.pw_gid for x in pwd.getpwall()} | {x.gr_gid for x in grp.getgrall()}
    uid = next((n for n in range(400, 500) if n not in used), None)
    if uid is None: raise SystemExit('No unused system identity available.')
    ds('-create', '/Groups/' + name)
    ds('-create', '/Groups/' + name, 'PrimaryGroupID', str(uid))
    ds('-create', '/Users/' + name)
    for key, value in [('UniqueID', str(uid)), ('PrimaryGroupID', str(uid)),
        ('NFSHomeDirectory', '/var/empty'), ('UserShell', '/usr/bin/false'),
        ('IsHidden', '1'), ('Password', '*'), ('AuthenticationAuthority', ';DisabledUser;'),
        ('RealName', 'IrnBru Isolated Preparation')]:
        ds('-create', '/Users/' + name, key, value)
    subprocess.run(['/usr/bin/dscacheutil', '-flushcache'], check=True)
    account = pwd.getpwnam(name)
group = grp.getgrnam(name)
if not (0 < account.pw_uid < 500 and account.pw_gid == group.gr_gid == account.pw_uid
        and account.pw_dir == '/var/empty' and account.pw_shell == '/usr/bin/false'
        and not group.gr_mem and account.pw_gecos == 'IrnBru Isolated Preparation'
        and sum(x.pw_uid == account.pw_uid for x in pwd.getpwall()) == 1):
    raise SystemExit('Existing preparation identity is not the expected isolated account.')
print('Isolated preparation account ready; it has no installation or credential authority.')
PY
