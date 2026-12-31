"""Test the CA publication gate without a network connection or signing key."""
import hashlib
import io
import json
from pathlib import Path
import shutil
import sys
import tarfile
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'Scripts/internal'))
import ca_catalog as ca


class CatalogTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.directory = Path(tmp.name).resolve() / 'core-post-install'
        self.directory.mkdir()
        prep = ROOT / 'Native/bru/preparation'
        shutil.copy(prep / 'ca-certificates.json', tmp.name)
        self.legacy = self.directory / 'legacy-ca-certificates.json'
        self.bottles = {}
        self.old = self.pin('2026-12-03', (prep / 'script-exemptions/ca-certificates.sh').read_bytes())
        self.new = self.pin('2099-01-01', b'echo reviewed\n')

    def pin(self, version, script, duplicate=False):
        buf = io.BytesIO()
        with tarfile.open(fileobj=buf, mode='w:gz') as tar:
            member = tarfile.TarInfo(f'{ca.CA}/{version}/{ca.SCRIPT}')
            member.size = len(script)
            tar.addfile(member, io.BytesIO(script))
            if duplicate:
                tar.addfile(member, io.BytesIO(script))
        blob = buf.getvalue()
        digest = hashlib.sha256(blob).hexdigest()
        url = f'https://ghcr.io/v2/homebrew/core/{ca.CA}/blobs/sha256:{digest}'
        self.bottles[url] = blob
        return dict(name=ca.CA, tap='homebrew/core', disabled=False, revision=0,
                    versions={'stable': version}, bottle={'stable': {'files': {
                        'all': {'url': url, 'sha256': digest}}}},
                    post_install_steps=json.loads((self.directory.parent / 'ca-certificates.json').read_bytes()),
                    irnbru_reviewed_scripts={ca.SCRIPT: hashlib.sha256(script).hexdigest()})

    def fields(self, pin):
        return ca.catalog_fields({ca.CA: pin}, self.directory, self.bottles.__getitem__)

    def test_keep_compatible_pin(self):
        self.assertEqual(self.fields(self.old), {'pins': {ca.CA: self.old}})
        with self.assertRaisesRegex(ValueError, 'preserve'):
            self.fields(self.new)
        self.legacy.write_text(json.dumps(self.new))
        with self.assertRaisesRegex(ValueError, 'legacy'):
            self.fields(self.new)
        self.legacy.write_text(json.dumps(self.old))
        fields = self.fields(self.new)
        self.assertEqual(fields['pins'][ca.CA], self.old)
        self.assertEqual(fields['caCertificates'], self.new)

    def test_reject_missing_pin_and_modified_recipe(self):
        with self.assertRaises(KeyError):
            ca.catalog_fields({}, self.directory)
        self.old['post_install_steps'][0]['args'].append('extra')
        with self.assertRaisesRegex(ValueError, 'invocation'):
            self.fields(self.old)

    def test_reject_unreleased_invocation_even_when_local_recipe_matches(self):
        self.old['post_install_steps'][0]['args'].append('extra')
        (self.directory.parent / 'ca-certificates.json').write_text(json.dumps(self.old['post_install_steps']))
        with self.assertRaisesRegex(ValueError, 'released workers'):
            self.fields(self.old)

    def test_reject_stale_digest_and_wrong_bottle(self):
        self.new['irnbru_reviewed_scripts'] = self.old['irnbru_reviewed_scripts']
        with self.assertRaisesRegex(ValueError, 'script differs'):
            self.fields(self.new)
        self.bottles[self.old['bottle']['stable']['files']['all']['url']] = b'broken'
        with self.assertRaisesRegex(ValueError, 'checksum'):
            self.fields(self.old)

    def test_reject_duplicate_scripts(self):
        self.legacy.write_text(json.dumps(self.old))
        with self.assertRaisesRegex(ValueError, 'one regular'):
            self.fields(self.pin('2099-01-01', b'echo reviewed\n', duplicate=True))


if __name__ == '__main__':
    unittest.main()
