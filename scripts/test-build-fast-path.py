#!/usr/bin/env python3
import importlib.util
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch


def load(name):
    spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name(name + '.py'))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


cache = load('build-cache')
cli = load('cli-current')


class FastPathTests(unittest.TestCase):
    def test_cli_requires_current_protected_binary_signature_and_path_setup(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp).resolve()
            source = root / 'source'
            source.write_bytes(b'client')
            prefix = root / 'prefix'
            (prefix / 'bin').mkdir(parents=True)
            link = prefix / 'bin/bru'
            link.write_bytes(source.read_bytes())
            link.chmod(0o555)
            path_file = root / 'paths/bru'
            path_file.parent.mkdir()
            path_file.write_bytes(b'/opt/bru/bin\n')
            with patch.object(cli, 'protected', side_effect=lambda path, **_: not path.is_symlink()), patch.object(cli.subprocess, 'run') as verify:
                self.assertTrue(cli.current(source, prefix, path_file))
                self.assertEqual(verify.call_args.args[0][-1], str(link))
                source.write_bytes(b'update')
                self.assertFalse(cli.current(source, prefix, path_file))
                link.unlink()
                os.link(source, link)
                source.chmod(0o755)
                self.assertTrue(cli.current(source, prefix, path_file))
                verify.side_effect = subprocess.CalledProcessError(1, 'codesign')
                with self.assertRaises(subprocess.CalledProcessError):
                    cli.current(source, prefix, path_file)
                verify.side_effect = None
                path_file.write_bytes(b'/other/bin\n')
                self.assertFalse(cli.current(source, prefix, path_file))
                path_file.write_bytes(b'/opt/bru/bin\n')
                link.unlink(); link.symlink_to('../pkg/bru/' + 'a' * 64 + '/bru')
                self.assertFalse(cli.current(source, prefix, path_file))
            with patch.object(cli, 'protected', return_value=False):
                self.assertFalse(cli.current(source, prefix, path_file))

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
                for name in ('Tests/AppTests/OnboardingTests.swift', 'docs/development.md', 'scripts/test-build-fast-path.py',
                             'Vendor/irnbru/site/src/index.njk', 'Vendor/irnbru/bru/tests/fixtures/version.json'):
                    other = root / name
                    other.parent.mkdir(parents=True, exist_ok=True)
                    other.write_text('test or documentation')
                self.assertEqual(before, cache.fingerprint())
                for name in ('Isotopes/gh-release.json', 'scripts/prepare-gh.py', 'Vendor/irnbru/bru/fixtures/preparation/ca-certificates.json'):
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
