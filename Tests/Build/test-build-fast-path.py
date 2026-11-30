#!/usr/bin/env python3
import importlib.util
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch


spec = importlib.util.spec_from_file_location('build-cache', Path(__file__).resolve().parents[2] / 'Scripts/internal' / 'build-cache.py')
cache = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cache)


class FastPathTests(unittest.TestCase):
    def test_source_content_additions_deletions_and_environment_invalidate(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            subprocess.run(['git', 'init', '-q', temp], check=True)
            source = root / 'Sources/App.swift'
            source.parent.mkdir()
            source.write_text('one')
            check_output = subprocess.check_output
            def output(command, **kwargs):
                if command[0] == 'git':
                    return check_output(command, **kwargs)
                return b'toolchain'
            with patch.object(cache, 'ROOT', root), patch.object(cache.subprocess, 'check_output', side_effect=output):
                before = cache.fingerprint()
                self.assertEqual(before, cache.fingerprint())
                source.write_text('two')
                self.assertNotEqual(before, cache.fingerprint())
                source.write_text('one')
                self.assertEqual(before, cache.fingerprint())
                with patch.dict(os.environ, {'RUSTFLAGS': '--cfg changed'}):
                    self.assertNotEqual(before, cache.fingerprint())
                for name in ('IRNBRU_SIGNING_IDENTITY', 'AV5_SIGNING_IDENTITY'):
                    with patch.dict(os.environ, {name: 'different signer'}):
                        self.assertNotEqual(before, cache.fingerprint())
                for name in ('Tests/AppTests/OnboardingTests.swift', 'Docs/development.md', 'Tests/Build/test-build-fast-path.py',
                             'Docs/Archive/Zerobrew/pkgx-installation.md', 'Native/bru/tests/fixtures/version.json'):
                    other = root / name
                    other.parent.mkdir(parents=True, exist_ok=True)
                    other.write_text('test or documentation')
                self.assertEqual(before, cache.fingerprint())
                for name in ('Cargo.lock', 'Cargo.toml', 'Native/bru/src/main.rs', 'Isotopes/gh/release.json', 'Scripts/internal/isotope-catalog.py',
                             'Resources/AppIcon.png', 'Resources/MenuBarSource.png', 'Scripts/prepare-app-icon.swift',
                             'Scripts/prepare-menu-icon.swift', 'Native/bru/preparation/ca-certificates.json'):
                    other = root / name
                    other.parent.mkdir(parents=True, exist_ok=True)
                    other.write_text('production input')
                    self.assertNotEqual(before, cache.fingerprint(), name)
                    other.unlink()
                other = source.with_name('New.swift'); other.write_text('new')
                self.assertNotEqual(before, cache.fingerprint())
                other.unlink(); source.unlink()
                self.assertNotEqual(before, cache.fingerprint())


if __name__ == '__main__':
    unittest.main()
