#!/usr/bin/env python3
"""macOS regression checks for the build-time installer restart decision."""
import importlib.util
from pathlib import Path
import shutil
import tempfile

spec = importlib.util.spec_from_file_location('comparison', Path(__file__).resolve().parents[2] / 'Scripts/internal' / 'installer-unchanged.py')
comparison = importlib.util.module_from_spec(spec)
spec.loader.exec_module(comparison)

with tempfile.TemporaryDirectory() as temp:
    old = Path(temp) / 'old.app'
    contents = old / 'Contents'
    for directory in ('Library/PrivilegedHelperTools', 'Library/LaunchDaemons', 'Resources/Isotopes'):
        (contents / directory).mkdir(parents=True)
    shutil.copy('/usr/bin/true', contents / 'Library/PrivilegedHelperTools/installer')
    resource = 'Contents/Resources/Isotopes/payload'
    (old / resource).write_bytes(b'original')
    new = Path(temp) / 'new.app'
    shutil.copytree(old, new)
    baseline = comparison.fingerprint(old)
    assert baseline == comparison.fingerprint(new)
    # App UI changes alone must not restart the installer.
    (new / 'Contents/Info.plist').write_text('UI version')
    assert baseline == comparison.fingerprint(new)
    (new / resource).write_bytes(b'changed')
    assert baseline != comparison.fingerprint(new)
    (new / resource).write_bytes(b'original')
    (new / resource).chmod(0o755)
    assert baseline != comparison.fingerprint(new)
    shutil.copy2(old / resource, new / resource)
    extra = new / 'Contents/Library/LaunchDaemons/service.plist'
    extra.write_text('changed launch configuration')
    assert baseline != comparison.fingerprint(new)
    extra.unlink()
    (new / resource).unlink()
    (new / resource).symlink_to(old / resource)
    assert baseline != comparison.fingerprint(new)
    executable = new / 'Contents/Library/PrivilegedHelperTools/installer'
    shutil.copy('/usr/bin/false', executable)
    assert baseline != comparison.fingerprint(new)
    executable.write_bytes(b'unsigned or corrupt')
    try:
        comparison.fingerprint(new)
    except comparison.subprocess.CalledProcessError:
        pass
    else:
        raise AssertionError('Unverifiable privileged code was accepted')
print('Installer comparison checks passed')
