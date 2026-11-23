"""Wait for ongoing package work before stopping the old bootstrapped daemon."""
from contextlib import ExitStack
import fcntl
import os
from pathlib import Path
import stat
import subprocess


def stop_when_idle():
    # Take the worker lock first. A worker can still need the publication lock.
    with ExitStack() as locks:
        for directory, name in [('/private/var/lib/irnbru', '.worker-lock'),
                                ('/opt/bru', '.installer-lock')]:
            # An enabled daemon may never have received its first request.
            # Walk the same protected directories as InstallationStore before creating a lock.
            parent = Path('/')
            for component in Path(directory).parts[1:]:
                parent /= component
                parent.mkdir(mode=0o755, exist_ok=True)
                info = parent.lstat()
                permissions = subprocess.check_output(['/bin/ls', '-lde', str(parent)]).split()[0]
                if (not stat.S_ISDIR(info.st_mode) or info.st_uid != 0 or
                        info.st_mode & 0o022 or b'+' in permissions):
                    raise RuntimeError(f'Unsafe installation directory: {parent}')
            fd = os.open(parent / name, os.O_RDONLY | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
            locks.callback(os.close, fd)
            info = os.fstat(fd)
            if not stat.S_ISREG(info.st_mode) or info.st_uid != 0 or info.st_nlink != 1 or info.st_mode & 0o077:
                raise RuntimeError(f'Unsafe installer lock: {parent / name}')
            fcntl.flock(fd, fcntl.LOCK_EX)
        subprocess.run(['/bin/launchctl', 'bootout', 'system/dev.mxcl.irnbru.bru-installer'], check=True)


if __name__ == '__main__':
    stop_when_idle()
