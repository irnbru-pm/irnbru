#!/usr/bin/env python3
"""Build the pinned, sealed arm64 gcloud Isotope without running SDK installers."""
import hashlib
import json
import os
import pathlib
import plistlib
import shutil
import subprocess
import sys
import re
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parents[1]
BUILD = ROOT.parents[1] / 'Build/Isotopes/gcloud'
LOCK = json.loads((ROOT / 'upstream.json').read_text())
BUNDLE = BUILD / 'Gcloud.app'
identity = os.environ.get('IRNBRU_SIGNING_IDENTITY', 'Developer ID Application: Max Howell (ZU76A67LGU)')

def run(*args):
    subprocess.run([str(a) for a in args], check=True)

def fetch(name):
    entry = LOCK[name]
    path = BUILD / (name + '.tar.gz')
    if not path.exists():
        with urllib.request.urlopen(entry['url'], timeout=60) as response, path.open('wb') as out:
            shutil.copyfileobj(response, out)
    if hashlib.sha256(path.read_bytes()).hexdigest() != entry['sha256']:
        raise ValueError(name + ' archive digest mismatch')
    return path

archive = BUILD / 'gcloud.tgz'
stamp = BUILD / 'inputs.json'
inputs_hash = hashlib.sha256(identity.encode())
for source in sorted([pathlib.Path(__file__), ROOT / 'upstream.json', *ROOT.glob('isotope/*.*'), *ROOT.glob('tests/*.py')]):
    inputs_hash.update(source.read_bytes())

BUILD.mkdir(parents=True, exist_ok=True)
if archive.is_file() and stamp.is_file():
    prior = json.loads(stamp.read_text())
    if prior['inputs'] == inputs_hash.hexdigest() and hashlib.sha256(archive.read_bytes()).hexdigest() == prior['digest']:
        sys.exit(0)
inputs = {name: fetch(name) for name in LOCK}
if BUNDLE.exists():
    shutil.rmtree(BUNDLE)
contents = BUNDLE / 'Contents'
resources = contents / 'Resources'
frameworks = resources
(resources).mkdir(parents=True)
(contents / 'MacOS').mkdir()
for name, destination in [('gcloud', resources), ('python', frameworks)]:
    run('/usr/bin/tar', '-xf', inputs[name], '-C', destination)
python = frameworks / 'python'
sdk = resources / 'google-cloud-sdk'
# Register on the real SDK dispatcher so nested SDK invocations use the same
# policy as the outer command. Fail the build if an SDK update moves the hook.
dispatcher = sdk / 'lib/googlecloudsdk/gcloud_main.py'
source = dispatcher.read_text()
registration = '  generated_cli = loader.Generate()'
if source.count(registration) != 1:
    raise ValueError('Review the gcloud dispatcher hook for this SDK release')
dispatcher.write_text(source.replace(registration,
    '  from av_store import check_command\n  loader.RegisterPreRunHook(check_command)\n' + registration))
run(python / 'bin/python3', '-B', '-m', 'unittest', 'discover', '-s', ROOT / 'tests', '-v')
# The Isotope offers gcloud only. No alternate executable can act as its Gate Client.
for path in [sdk / 'bin', sdk / 'platform', python / 'bin', python / 'lib/python3.13/site-packages']:
    if path.exists():
        shutil.rmtree(path)
for path in BUNDLE.rglob('__pycache__'):
    shutil.rmtree(path)
for path in BUNDLE.rglob('*.pyc'):
    path.unlink()
for name in ('av_store.py', 'bootstrap.py'):
    shutil.copy2(ROOT / 'isotope' / name, resources / name)

run('clang++', '-std=c++17', '-mmacosx-version-min=14.4', '-fblocks',
    '-I' + str(python / 'include/python3.13'), ROOT / 'isotope/main.cc',
    '-L' + str(python / 'lib'), '-lpython3.13', '-framework', 'CoreFoundation',
    '-framework', 'Security', '-Wl,-rpath,@executable_path/../Resources/python/lib',
    '-o', contents / 'MacOS/gcloud')
info = {'CFBundleIdentifier': 'dev.mxcl.irnbru.gcloud', 'CFBundleExecutable': 'gcloud',
        'CFBundlePackageType': 'APPL', 'CFBundleVersion': LOCK['gcloud']['version'],
        'LSMinimumSystemVersion': '14.4'}
(contents / 'Info.plist').write_bytes(plistlib.dumps(info))
magic = {b'\xcf\xfa\xed\xfe', b'\xce\xfa\xed\xfe', b'\xca\xfe\xba\xbe', b'\xbe\xba\xfe\xca'}
for path in BUNDLE.rglob('*'):
    if path.is_symlink():
        if not path.resolve().is_relative_to(BUNDLE.resolve()):
            raise ValueError('Escaping bundle link: ' + str(path))
        continue
    if path.is_file():
        with path.open('rb') as stream:
            native = stream.read(4) in magic
        path.chmod(0o755 if native or path.stat().st_mode & 0o111 else 0o644)
        if native and path != contents / 'MacOS/gcloud':
            if path.suffix == '.dylib':
                # Homebrew preserves @rpath IDs, but rewrites bare Tcl IDs.
                # Normalize before signing so staging preserves the resource seal.
                run('/usr/bin/install_name_tool', '-id',
                    '@rpath/' + str(path.relative_to(python / 'lib')), path)
            run('/usr/bin/codesign', '--force', '--sign', identity, '--options', 'runtime', '--timestamp', path)
    elif path.is_dir():
        path.chmod(0o755)
run('/usr/bin/codesign', '--force', '--sign', identity, '--options', 'runtime', '--timestamp', BUNDLE)
run('/usr/bin/codesign', '--verify', '--deep', '--strict', '--all-architectures', BUNDLE)
archive = BUILD / 'gcloud.tgz'
run('/usr/bin/tar', '-czf', archive, '-C', BUILD, 'Gcloud.app')
digest = hashlib.sha256(archive.read_bytes()).hexdigest()
description = subprocess.check_output(['/usr/bin/codesign', '-dvvv', BUNDLE], stderr=subprocess.STDOUT).decode()
code_hash = re.search(r'^CDHash=([0-9a-f]+)$', description, re.M).group(1)
stamp.write_text(json.dumps(dict(inputs=inputs_hash.hexdigest(), digest=digest, code_hash=code_hash)))
print(digest, archive)
