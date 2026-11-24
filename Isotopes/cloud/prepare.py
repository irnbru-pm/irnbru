"""Build a sealed arm64 CLI from pinned vendor inputs and publish its local app pin."""
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parent
repo = root.parents[1]
tool = sys.argv[1]
assert tool in ('az', 'doctl')
name = tool.capitalize()
src = root.parent / tool
build = src / 'build'
build.mkdir(exist_ok=True)
lock = open(build / 'prepare.lock', 'a')
fcntl.flock(lock, fcntl.LOCK_EX)
inputs = json.loads((root / 'inputs.json').read_text())
identity = 'Developer ID Application: Max Howell (ZU76A67LGU)'
archive = build / (tool + '.tgz')
receipt = build / 'receipt.json'
pin = repo / f'Sources/IrnBruInstallation/Generated{name}Pin.swift'


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def run(*args, **kwargs):
    subprocess.run(args, check=True, **kwargs)


def unpack(component, destination):
    spec = inputs[component]
    pkg = build / (component + '-input.tgz')
    if not pkg.exists() or digest(pkg) != spec['sha256']:
        run('curl', '-fLsS', '--proto', '=https', '--proto-redir', '=https', spec['url'], '-o', pkg)
    if digest(pkg) != spec['sha256']:
        raise ValueError('Input digest mismatch: ' + component)
    run('tar', 'xf', pkg, '-C', destination)


def sign(path):
    run('codesign', '-f', '-s', identity, '--options', 'runtime', '--timestamp', path)


key = [digest(p) for p in sorted([*root.glob('*.py'), *root.glob('*.json'), *root.glob('*.mm'),
                                  *src.glob('*.cc'), *src.glob('*.py'), *src.glob('*.patch')])]
old = json.loads(receipt.read_text()) if receipt.exists() else {}
if old.get('inputs') != key or not archive.exists() or digest(archive) != old.get('digest'):
    with tempfile.TemporaryDirectory(dir=build) as temp:
        stage = Path(temp)
        bundle = stage / (name + '.app')
        contents = bundle / 'Contents'
        mac, helpers, resources = (contents / folder for folder in ('MacOS','Helpers','Resources'))
        for directory in (mac,helpers,resources):
            directory.mkdir(parents=True)
        worker = helpers / 'worker'
        unpack(tool, stage)
        if tool == 'doctl':
            tree = stage / ('doctl-' + inputs[tool]['version'])
            run('patch','-s','-p1','-i',src / 'upstream.patch',cwd=tree)
            major, minor, patch = inputs[tool]['version'].split('.')
            versions = {'Major': major, 'Minor': minor, 'Patch': patch, 'Label': 'release'}
            flags = ' '.join(f'-X github.com/digitalocean/doctl.{key}={value}' for key, value in versions.items())
            run('go','build','-ldflags',flags,'-mod=vendor','-trimpath','-buildvcs=false','-o',worker,'./cmd/doctl',cwd=tree)
            shutil.copy(tree / 'LICENSE.txt', resources)
        else:
            unpack('python',resources)
            python = resources / 'python'
            (stage / 'libexec/lib/python3.14/site-packages').rename(resources / 'sdk')
            for filename in ['LICENSE','ThirdPartyNotices.txt','NOTICE.txt']:
                shutil.copy(stage / filename, resources)
            for filename in ['bootstrap.py','store.py']:
                shutil.copy(src / filename, resources)
            (resources / 'extensions').mkdir()
            shutil.rmtree(python / 'bin')
            for cache in resources.rglob('__pycache__'):
                shutil.rmtree(cache)
            run('clang++','-std=c++17','-I'+str(python/'include/python3.14'),src/'worker.cc',
                '-L'+str(python/'lib'),'-lpython3.14','-Wl,-rpath,@executable_path/../Resources/python/lib','-o',worker)
            for path in resources.rglob('*'):
                if path.is_symlink():
                    if not path.resolve().is_relative_to(resources): raise ValueError('external link: '+str(path))
                elif path.is_file():
                    with path.open('rb') as stream:
                        native = stream.read(4) in (b'\xcf\xfa\xed\xfe', b'\xca\xfe\xba\xbe')
                    if native: sign(path)
        run('clang++','-std=c++17','-fobjc-arc','-framework','Foundation','-framework','Security',
            f'-DTOOL="{tool}"',f'-DBUNDLE="{name}"','-D'+tool.upper(),root/'launcher.mm','-o',mac/tool)
        (contents/'Info.plist').write_bytes(plistlib.dumps(dict(CFBundleIdentifier='dev.mxcl.irnbru.'+tool,
            CFBundleExecutable=tool,CFBundlePackageType='APPL',CFBundleVersion=inputs[tool]['version'])))
        sign(worker)
        sign(bundle)
        run('codesign','--verify','--deep','--strict',bundle)
        details = subprocess.check_output(['codesign','-dvvv',bundle], stderr=subprocess.STDOUT,text=True)
        run('tar','czf',stage/'artifact.tgz','-C',stage,bundle.name,env=dict(os.environ,COPYFILE_DISABLE='1'))
        (stage/'artifact.tgz').replace(archive)
        old = dict(inputs=key,digest=digest(archive),codeHash=re.search(r'^CDHash=(\w+)$',details,re.M)[1])
        receipt.write_text(json.dumps(old))
source = f'''// Generated by Isotopes/cloud/prepare.py.
extension {name}Build {{
    static let catalog = Catalog(digest: "{old['digest']}", version: "{inputs[tool]['version']}", size: {archive.stat().st_size})
    static let codeHash = "{old['codeHash']}"
}}
'''
if not pin.exists() or pin.read_text()!=source: pin.write_text(source)
