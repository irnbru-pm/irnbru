"""Prepare the unsigned fields. Also embedded in the installed catalog signer."""
import base64
import zlib
import hashlib
import json
from pathlib import Path

if __name__ != '__main__':
    from .ca_catalog import catalog_fields, download, read_catalog_file


def read_inputs(root, verify_bottles=False):
    directory = root / 'Native/bru/preparation/core-post-install'

    pins = json.loads(read_catalog_file(directory / 'pins.json'))
    fields = catalog_fields(pins, directory, download if verify_bottles else None)
    # Released workers can defer the original fc-cache invocation only.
    legacy = json.loads(read_catalog_file(directory / 'legacy-fontconfig.json'))
    if (legacy['name'] != 'fontconfig' or legacy['tap'] != 'homebrew/core' or legacy['disabled']
            or legacy['post_install_steps'] != [
                {'type': 'run', 'command': {'base': 'bin', 'path': 'fc-cache'},
                 'args': ['--force', '--really-force', '--verbose']}] or pins['fontconfig']['name'] != 'fontconfig'):
        raise ValueError('Incompatible fontconfig pin')
    fields['fontconfig'] = pins['fontconfig']
    fields['pins'] = {**fields['pins'], 'fontconfig': legacy}
    vendors = json.loads(read_catalog_file(directory / 'vendors.json'))
    manifest = read_catalog_file(root / 'Isotopes/aws/manifest.json', 4 << 20)
    if (hashlib.sha256(manifest).hexdigest() != vendors['aws']['manifestDigest']
            or json.loads(manifest)['version'] != vendors['aws']['version']):
        raise ValueError('AWS manifest differs from vendors.json')
    fields['vendors'] = vendors
    encoder = zlib.compressobj(level=9, wbits=-15)
    fields['awsManifestDeflate'] = base64.b64encode(encoder.compress(manifest) + encoder.flush()).decode()
    return fields


if __name__ == '__main__':
    # In the signer this source follows the frozen copy of ca_catalog.py.
    import sys
    print(json.dumps(read_inputs(Path(sys.argv[1]), verify_bottles=True), allow_nan=False, separators=(',', ':')))
