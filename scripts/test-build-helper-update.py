"""Exercise the install flow with disposable bundles and stand-ins for macOS services."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


class HelperUpdateTests(unittest.TestCase):
    def deploy(self, registered, changed, check_exit=0, app_current=False):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            scripts = root / 'scripts'
            scripts.mkdir()
            commands = root / 'commands'
            commands.mkdir()
            applications = root / 'Applications'
            applications.mkdir()
            old = applications / 'IrnBru.app'
            new = root / 'staged.app'
            events = root / 'events'

            def executable(path, contents):
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text('#!/bin/sh\n' + contents + '\n')
                path.chmod(0o755)

            for bundle, version in [(old, 'new' if app_current else 'old'), (new, 'new')]:
                (bundle / 'Contents/Library/PrivilegedHelperTools').mkdir(parents=True)
                (bundle / 'identity').write_text(version)
                executable(bundle / 'Contents/MacOS/IrnBru', 'echo "$1" >> "$events"')
                executable(bundle / 'Contents/Library/LoginItems/IrnBru Helper.app/Contents/MacOS/IrnBruHelper',
                           f'echo "$1" >> "$events"; exit {check_exit}')
            (scripts / 'build-cache.py').write_text(f'print({str(new)!r})')
            (scripts / 'installer-unchanged.py').write_text(f'raise SystemExit({int(changed)})')
            executable(scripts / 'signed-code-identity.sh', 'cat "$1/identity"')
            executable(scripts / 'install-cli.sh', 'echo unexpected-cli-setup >> "$events"; exit 99')
            executable(commands / 'codesign', 'exit 0')
            executable(commands / 'launchctl',
                       'test "$1 $2" = "print system/dev.mxcl.irnbru.bru-installer" && test "$registered" = yes')
            executable(commands / 'sudo', 'echo "stop $*" >> "$events"')
            for command in ['pkill', 'pgrep']:
                executable(commands / command, 'exit 1')
            script = Path(__file__).with_name('build.sh').read_text().replace('/Applications/', str(applications) + '/')
            (scripts / 'build.sh').write_text(script)
            env = dict(os.environ, events=str(events), registered='yes' if registered else 'no',
                       PATH=str(commands) + ':/usr/bin:/bin:/usr/sbin:/sbin', HOME=str(root))
            result = subprocess.run(['bash', scripts / 'build.sh', '--install'], env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, check_exit, result.stderr)
            return events.read_text().splitlines() if events.exists() else []

    def test_only_changed_registered_service_is_refreshed(self):
        self.assertEqual(self.deploy(False, True), [])
        self.assertEqual(self.deploy(True, False), [])
        self.assertEqual(self.deploy(True, True), [
            'stop /usr/bin/python3 -I scripts/stop-installer-for-update.py',
            '--refresh-installed-helper', '--check-installer'])

    def test_current_app_skips_deployment_and_cli_setup(self):
        self.assertEqual(self.deploy(True, False, app_current=True), [])

    def test_failed_health_check_fails_install(self):
        self.assertEqual(self.deploy(True, True, check_exit=1)[-1], '--check-installer')


if __name__ == '__main__':
    unittest.main()
