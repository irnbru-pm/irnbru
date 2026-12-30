#!/usr/bin/env python3
"""Prepare the pinned vendor distribution without executing installer scripts."""
import hashlib, json, os, pathlib, plistlib, shutil, stat, subprocess, tempfile, urllib.request
import xml.etree.ElementTree as ET

ROOT = pathlib.Path(__file__).resolve().parents[2]
PIN = json.loads((ROOT / 'Native/bru/preparation/core-post-install/vendors.json').read_bytes())['aws']
VERSION = PIN['version']
PACKAGE_SHA = PIN['packageDigest']
DEST = ROOT / 'Build/catalog' / f'aws-{VERSION}'
REQUIREMENT = '=anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "94KV3E626L"'
MACH = {bytes.fromhex(x) for x in ['feedface', 'cefaedfe', 'feedfacf', 'cffaedfe', 'cafebabe', 'bebafeca', 'cafebabf', 'bfbafeca']}

def run(*args):
    return subprocess.check_output(args, stderr=subprocess.STDOUT, env={'PATH':'/usr/bin:/bin:/usr/sbin:/sbin', 'LC_ALL':'C'}).decode()

def manifest(root, version):
    files = []
    total = 0
    for path in sorted(root.rglob('*')):
        info = path.lstat()
        assert not path.is_symlink() and not info.st_mode & 0o7000, path
        if path.is_dir(): continue
        assert stat.S_ISREG(info.st_mode) and info.st_nlink == 1, path
        name = path.relative_to(root).as_posix()
        assert all(ord(c) >= 32 and ord(c) != 127 for c in name)
        data = path.read_bytes(); total += len(data)
        native = data[:4] in MACH
        if native:
            run('/usr/bin/codesign', '--verify', '--strict', '-R', REQUIREMENT, str(path))
            details = run('/usr/bin/codesign', '-d', '-vvv', str(path))
            assert 'flags=0x10000(runtime)' in details and 'Timestamp=' in details, path
            assert 'arm64' in run('/usr/bin/lipo', '-archs', str(path)), path
            ent = subprocess.run(['/usr/bin/codesign', '-d', '--entitlements', ':-', str(path)], capture_output=True, check=True).stdout
            if ent:
                values = plistlib.loads(ent)
                assert not any(k in values for k in ['com.apple.security.get-task-allow', 'com.apple.security.cs.allow-dyld-environment-variables', 'com.apple.security.cs.disable-library-validation', 'com.apple.security.cs.disable-executable-page-protection', 'com.apple.security.cs.debugger']), path
        files.append(dict(path=name, digest=hashlib.sha256(data).hexdigest(), size=len(data), executable=bool(info.st_mode & 0o111), native=native))
        assert len(files) <= 12000 and total <= 512 * 1024 * 1024
    assert any(f['path'] == 'aws' and f['native'] for f in files)
    return json.dumps(dict(format=1, version=version, files=files), separators=(',', ':'), sort_keys=True).encode()

def verify(package, temp, version):
    signature = run('/usr/sbin/pkgutil', '--check-signature', str(package))
    for text in ['Status: signed by a developer certificate issued by Apple for distribution', 'Notarization: trusted by the Apple notary service', 'Signed with a trusted timestamp on:', 'Developer ID Installer: AMZN Mobile LLC (94KV3E626L)']:
        assert text in signature, signature
    run('/usr/sbin/spctl', '--assess', '--type', 'install', '--verbose=4', str(package))
    expanded = temp / 'expanded'
    run('/usr/sbin/pkgutil', '--expand-full', str(package), str(expanded))
    component = expanded / 'aws-cli.pkg'
    info = ET.parse(component / 'PackageInfo').getroot()
    assert info.attrib['identifier'] == 'com.amazon.aws.cli2' and info.attrib['version'] == version
    payload = component / 'Payload/aws-cli'
    return payload, manifest(payload, version)

if __name__ == "__main__":
    DEST.parent.mkdir(parents=True, exist_ok=True)
    if not DEST.exists():
        with tempfile.TemporaryDirectory(dir=DEST.parent, prefix='aws-prepare.') as temp:
            temp = pathlib.Path(temp); package = temp / 'AWSCLIV2.pkg'
            class NoRedirect(urllib.request.HTTPRedirectHandler):
                def redirect_request(self, *args, **kwargs): return None
            opener = urllib.request.build_opener(NoRedirect())
            with opener.open(f'https://awscli.amazonaws.com/AWSCLIV2-{VERSION}.pkg', timeout=180) as response:
                data = response.read(128 * 1024 * 1024 + 1)
            assert len(data) <= 128 * 1024 * 1024 and hashlib.sha256(data).hexdigest() == PACKAGE_SHA
            package.write_bytes(data)
            payload, _ = verify(package, temp, VERSION)
            shutil.move(str(payload), DEST)
    value = manifest(DEST, VERSION)
    assert hashlib.sha256(value).hexdigest() == PIN['manifestDigest'], 'Cached AWS distribution differs from reviewed manifest'
    (ROOT / 'Isotopes/aws/manifest.json').write_bytes(value)
    (ROOT / 'Build/catalog/aws-manifest.json').write_bytes(value)
    digest = hashlib.sha256(value).hexdigest()
    print(f'Verified AWS CLI {VERSION}: {len(json.loads(value)["files"])} files, manifest {digest}')
