"""Exercise the install flow with disposable bundles and stand-ins for macOS services."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


class HelperUpdateTests(unittest.TestCase):
    def deploy(self, changed, app_current=False, run=False):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            scripts = root / 'Scripts'
            (scripts / 'internal').mkdir(parents=True)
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

            menu_path = Path("Contents/Library/LoginItems/IrnBru Helper.app/Contents/MacOS/IrnBruHelper")
            for bundle, version in [(old, 'new' if app_current else 'old'), (new, 'new')]:
                (bundle / 'Contents/Library/PrivilegedHelperTools').mkdir(parents=True)
                helper = bundle / 'Contents/Library/PrivilegedHelperTools/IrnBruInstaller'
                helper.write_text(version if changed else 'same')
                plist = bundle / 'Contents/Library/LaunchDaemons/dev.mxcl.irnbru.bru-installer.plist'
                plist.parent.mkdir()
                plist.write_text(version if changed else 'same')
                (bundle / 'identity').write_text(version)
                executable(bundle / 'Contents/MacOS/IrnBru', 'echo "$1" >> "$events"')
                executable(bundle / menu_path, "exit 0 # " + (version if changed else "same"))
            installed = old / 'Contents/Library/PrivilegedHelperTools/IrnBruInstaller'
            original = installed.stat().st_ino
            original_menu = (old / menu_path).stat().st_ino
            (scripts / 'internal/build-cache.py').write_text(f'print({str(new)!r})')
            executable(scripts / 'internal/signed-code-identity.sh', 'cat "$1/identity"')
            executable(commands / 'codesign', 'exit 0')
            executable(commands / 'launchctl', 'echo unexpected-service-change >> "$events"; exit 99')
            executable(commands / 'sudo', 'echo unexpected-sudo >> "$events"; exit 99')
            executable(commands / 'open', 'echo open >> "$events"')
            executable(commands / 'pkill', 'case "$*" in *Helper*) exit 99;; *) exit 1;; esac')
            executable(commands / 'pgrep', 'exit 1')
            script = (Path(__file__).resolve().parents[2] / 'Scripts/build.sh').read_text().replace('/Applications/', str(applications) + '/')
            (scripts / 'build.sh').write_text(script)
            env = dict(os.environ, events=str(events),
                       PATH=str(commands) + ':/usr/bin:/bin:/usr/sbin:/sbin', HOME=str(root))
            result = subprocess.run(['bash', scripts / 'build.sh', '--install'] + (['--run'] if run else []), env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(installed.stat().st_ino == original, app_current or not changed)
            self.assertEqual((old / menu_path).stat().st_ino == original_menu, app_current or not changed)
            return events.read_text().splitlines() if events.exists() else []

    def test_install_leaves_helper_updates_for_launch(self):
        self.assertEqual(self.deploy(changed=False), [])
        self.assertEqual(self.deploy(changed=True), [])

    def test_current_app_skips_deployment_and_cli_setup(self):
        self.assertEqual(self.deploy(changed=False, app_current=True), [])

    def test_run_opens_the_new_app(self):
        self.assertEqual(self.deploy(changed=True, run=True), ['open'])


if __name__ == '__main__':
    unittest.main()
