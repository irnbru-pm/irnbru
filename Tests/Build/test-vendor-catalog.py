"""Exercise vendor discovery without downloads, developer credentials or a signing key."""
import json
from pathlib import Path
import runpy
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
script = runpy.run_path(str(ROOT / 'Scripts/update-vendors'))
refresh = script['refresh']


def release(tag):
    return dict(tag_name=tag, prerelease=False, draft=False, assets=[])


class VendorTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.directory = Path(tmp.name)
        self.pins = {name: {'version': '2.9.0'} for name in ('mise', 'uv', 'aws')}
        self.responses = iter([release('v2.9.0'), release('2.9.0'),
                               [{'name': '2.11.0-preview'}, {'name': '2.10.0'}, {'name': '2.9.0'}]])
        replacements = patch.dict(refresh.__globals__, {
            'github': lambda *_: next(self.responses),
            'fetch': self.reject_download,
        })
        replacements.start()
        self.addCleanup(replacements.stop)

    def reject_download(self, *_):
        self.fail('Unexpected download')

    def test_check_only_does_not_fetch_packages_or_change_pins(self):
        before = json.dumps(self.pins)
        refresh(self.directory, self.pins, True)
        self.assertEqual(json.dumps(self.pins), before)

    def test_aws_selects_stable_version_numerically_and_checks_package(self):
        def fetch(url):
            self.assertEqual(url, 'https://awscli.amazonaws.com/AWSCLIV2-2.10.0.pkg')
            return b'package'

        with patch.dict(refresh.__globals__, fetch=fetch), patch.object(
                script['prepare'], 'verify', return_value=(None, b'manifest')) as verify:
            self.assertEqual(refresh(self.directory, self.pins, False), b'manifest')
            verify.assert_called_once_with(self.directory / 'AWSCLIV2.pkg', self.directory, '2.10.0')
        self.assertEqual(self.pins['aws']['manifestDigest'], script['sha'](b'manifest'))

    def test_rejects_downgrade_and_prerelease(self):
        for tag in ['v2.8.9', 'v2.10.0-beta.1', 'v2.9.1/other']:
            self.responses = iter([release(tag)])
            with self.assertRaises(ValueError):
                refresh(self.directory, self.pins, False)

    def test_rejects_archive_substitution_before_extracting(self):
        self.responses = iter([release('v2.10.0')])
        with patch.dict(refresh.__globals__, fetch=lambda _: b'changed'):
            with self.assertRaisesRegex(ValueError, 'digest mismatch'):
                refresh(self.directory, self.pins, False)
        self.assertEqual(self.pins['mise']['version'], '2.9.0')


if __name__ == '__main__':
    unittest.main()
