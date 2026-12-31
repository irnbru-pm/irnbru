"""Keep the old workers' CA pin usable when signing new script bytes."""
import gzip
import hashlib
import io
import json
import re
import subprocess
import tarfile

CA = 'ca-certificates'
SCRIPT = 'libexec/post-install'
LEGACY = 'da9391b40cabf30802bab7f27cfbdd4292bbc79155a4731e671526351ee24825'


def download(url):
    return subprocess.run([
        'curl', '-qfsSL', '--proto', '=https', '--proto-redir', '=https',
        '--max-time', '60', '--max-filesize', '4194304',
        '-H', 'Authorization: Bearer QQ==', url,
    ], stdout=subprocess.PIPE, check=True).stdout


def verify_bottle(pin, fetch):
    files = pin['bottle']['stable']['files']
    if set(files) != {'all'}:
        raise ValueError('expected one universal CA bottle')
    bottle = files['all']
    digest = bottle['sha256']
    url = f'https://ghcr.io/v2/homebrew/core/{CA}/blobs/sha256:{digest}'
    if not re.fullmatch('[0-9a-f]{64}', digest) or bottle['url'] != url:
        raise ValueError('unexpected CA bottle location')
    blob = fetch(url)
    if hashlib.sha256(blob).hexdigest() != digest:
        raise ValueError('CA bottle checksum mismatch')

    # Inspect only. Never extract or execute candidate code on the signing Mac.
    with gzip.GzipFile(fileobj=io.BytesIO(blob)) as stream:
        data = stream.read(16 * 1024 * 1024 + 1)
    if len(data) > 16 * 1024 * 1024:
        raise ValueError('oversized CA bottle')
    version = pin['versions']['stable']
    if pin['revision']:
        version += f"_{pin['revision']}"
    with tarfile.open(fileobj=io.BytesIO(data), mode='r:') as archive:
        members = [m for m in archive if m.name == f'{CA}/{version}/{SCRIPT}']
        if len(members) != 1 or not members[0].isfile() or not 0 < members[0].size <= 65536:
            raise ValueError('expected one regular CA post-install script up to 64 KiB')
        script = archive.extractfile(members[0]).read()
    if '\0' in script.decode('utf-8') or hashlib.sha256(script).hexdigest() != pin['irnbru_reviewed_scripts'][SCRIPT]:
        raise ValueError('CA bottle script differs from the reviewed SHA-256')


def read_catalog_file(path, limit=2 << 20):
    if path.resolve() != path.absolute() or not path.is_file():
        raise ValueError(f'Expected a regular catalog file at {path}')
    with path.open('rb') as stream:
        data = stream.read(limit + 1)
    if len(data) > limit:
        raise ValueError(f'Oversized catalog file at {path}')
    return data


def catalog_fields(pins, directory, fetch=None):
    recipe = json.loads(read_catalog_file(directory.parent / 'ca-certificates.json'))

    # Editing the worker recipe alongside pins.json must not silently
    # change the invocation sent to already released workers.
    if recipe != [{'type': 'run', 'command': {'base': 'libexec', 'path': 'post-install'},
                   'args': ['{{pkgshare}}/cacert.pem', '{{pkgetc}}/cert.pem']}]:
        raise ValueError('CA invocation changed. Preserve compatibility with released workers before signing.')

    def validate(pin):
        if (pin['name'] != CA or pin['tap'] != 'homebrew/core' or pin['disabled']
                or pin.get('post_install_defined') or pin['post_install_steps'] != recipe):
            raise ValueError('unsupported CA formula or post-install invocation')
        scripts = pin['irnbru_reviewed_scripts']
        if set(scripts) != {SCRIPT} or not re.fullmatch('[0-9a-f]{64}', scripts[SCRIPT]):
            raise ValueError('expected one reviewed CA script SHA-256')
        return scripts[SCRIPT]

    current = pins[CA]
    fields = {'pins': pins}
    if validate(current) != LEGACY:
        # Keep the last compatible pin explicit and reviewable. Never send a
        # new script to clients that compare against compiled-in script bytes.
        path = directory / 'legacy-ca-certificates.json'
        if not path.exists():
            raise ValueError(f'preserve the last compatible CA pin in {path.name} before advancing')
        legacy = json.loads(read_catalog_file(path))
        if validate(legacy) != LEGACY:
            raise ValueError('incompatible legacy CA script')
        fields = {'pins': {**pins, CA: legacy}, 'caCertificates': current}
    if fetch:
        verify_bottle(current, fetch)
        if 'caCertificates' in fields:
            verify_bottle(fields['pins'][CA], fetch)
    return fields
