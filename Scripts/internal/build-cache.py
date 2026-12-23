#!/usr/bin/env python3
"""Reuse a signed staged bundle only for identical source and build inputs."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
CACHE = ROOT / 'Build/build-cache.json'


# Inputs consumed by build-app.sh and its preparation scripts. Some Rust preparation inputs
# are embedded in the shipped executable via include_str!, so keep them here.
APP_INPUTS = (
    'VERSION', 'Scripts/internal/component-versions.json', 'LICENSE', 'Package*.swift', 'Sources', 'Isotopes/*/release.json', 'Isotopes/aws/manifest.json',
    'Resources/ApprovalChime.m4a', 'Resources/BackgroundApprovalChime.wav', 'Resources/AppIcon.png', 'Resources/MenuBarSource.png',
    'Docs/Integrations/intermediaries.md', 'Scripts/prepare-app-icon.swift', 'Scripts/prepare-menu-icon.swift',
    '.cargo', 'rust-toolchain*', 'Native/*/Cargo.*', 'Native/*/build.rs', 'Native/*/src/*',
    'Cargo.toml', 'Cargo.lock', 'Tools/*/Cargo.toml',
    'Native/link-swift.rs', 'Native/bru-cli/src', 'Native/bru-types/src', 'Native/bru/src', 'Native/zb_io/src', 'Native/zb_core/src',
    'Native/bru/preparation/core-post-install/rejected.json', 'Native/bru/preparation/ca-certificates.json', 'Native/bru/preparation/rustup.json',
    'Native/bru/preparation/script-exemptions/ca-certificates.sh',
    'Scripts/build.sh', 'Scripts/internal/build-cache.py', 'Scripts/build-app.sh', 'Scripts/internal/installer-unchanged.py',
    'Scripts/internal/prepare-formula-ruby.py', 'Scripts/internal/prepare-formula-python.py', 'Scripts/internal/prepare-helper-signing.py', 'Scripts/internal/isotope-catalog.py',
    'Scripts/internal/prepare-aws-launcher.sh', 'Scripts/internal/signed-code-identity.sh',
)

# Tools selected through PATH by the build scripts and native dependencies.
BUILD_TOOLS = (
    'bash', 'python3', 'git', 'cargo', 'rustc', 'swift', 'xcrun', 'xcodebuild',
    'cc', 'c++', 'clang', 'clang++', 'ar', 'ranlib', 'ld',
    'cmake', 'make', 'ninja', 'nasm', 'pkg-config',
    'codesign', 'security', 'ditto',
)


def fingerprint(details=None):
    digest = hashlib.sha256()
    def add(name, data):
        if details is not None: details[name] = hashlib.sha256(data).hexdigest()
        digest.update(name.encode() + b'\0' + str(len(data)).encode() + b'\0' + data)
    paths = subprocess.check_output(['git', 'ls-files', '-z', '--cached', '--others', '--exclude-standard', '--', *APP_INPUTS], cwd=ROOT).split(b'\0')
    for raw in sorted(set(paths)):
        if not raw: continue
        path = ROOT / os.fsdecode(raw)
        if path.exists() or path.is_symlink():
            add(str(path) + ":mode", str(path.lstat().st_mode).encode())
        if path.is_symlink():
            add(str(path), os.readlink(path).encode())
            if path.is_file(): add(str(path) + ":target", path.read_bytes())
        elif path.is_file():
            add(str(path), path.read_bytes())
        elif not path.exists():
            add(str(path), b'missing')
    for key, value in sorted(os.environ.items()):
        if key == 'RUST_LOG':
            continue
        if key.startswith(('IRNBRU_', 'AV5_', 'RUST', 'CARGO', 'SWIFT', 'MACOSX_')) or key in ('DEVELOPER_DIR', 'SDKROOT', 'CC', 'CXX', 'CFLAGS', 'CXXFLAGS', 'LDFLAGS'):
            add(key, value.encode())
    for tool in BUILD_TOOLS:
        executable = shutil.which(tool)
        add(f'PATH selects {tool}', os.fsencode(os.path.realpath(executable)) if executable else b'missing')
    profile = Path(os.environ.get('IRNBRU_HELPER_PROFILE', os.environ.get('AV5_HELPER_PROFILE', str(Path.home() / 'Library/MobileDevice/Provisioning Profiles/IrnBru_Helper_Developer_ID.provisionprofile'))))
    for path in [profile, Path.home() / '.cargo/config', Path.home() / '.cargo/config.toml', ROOT / 'Package.resolved']:
        add(str(path), path.read_bytes() if path.is_file() else b'missing')
    # An unqualified xcrun can select the standalone Command Line Tools SDK even with Xcode active.
    sdk = os.environ.get('SDKROOT') or 'macosx'
    for command in [['xcrun', '--find', 'swift'], ['swift', '--version'], ['rustc', '-vV'], ['cargo', '--version'], ['xcodebuild', '-version'], ['xcrun', '--sdk', sdk, '--show-sdk-path'], ['xcrun', '--sdk', sdk, '--show-sdk-version'], ['security', 'find-identity', '-v', '-p', 'codesigning']]:
        add(' '.join(command), subprocess.check_output(command, stderr=subprocess.STDOUT))
    # shortcut: edits inside ignored dependency/build caches require build.sh --force.
    return digest.hexdigest()


def main():
    if sys.argv[1] == 'fingerprint':
        print(fingerprint())
    elif sys.argv[1] == 'read':
        record = json.loads(CACHE.read_text())
        app = Path(record['app'])
        details = {}
        if record['fingerprint'] != fingerprint(details):
            old = record.get('inputs', {})
            changed = sorted(key for key in old.keys() | details.keys() if old.get(key) != details.get(key))
            if old:
                print('Build cache miss; changed inputs: ' + ', '.join(changed[:8]) + (' …' if len(changed) > 8 else ''), file=sys.stderr)
            else:
                print('Build cache miss; source or build environment changed.', file=sys.stderr)
            return 1
        if app.is_symlink() or not app.is_dir():
            print('Build cache miss; staged app is missing or redirected.', file=sys.stderr)
            return 1
        subprocess.run(['codesign', '--verify', '--strict', '--deep', '-R', '=identifier "dev.mxcl.irnbru" and anchor apple generic and certificate leaf[subject.OU] = "ZU76A67LGU"', str(app)], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        identity = subprocess.check_output(['bash', str(ROOT / 'Scripts/internal/signed-code-identity.sh'), str(app)]).decode()
        if identity != record['identity']: return 1
        print(app)
    else:
        app = Path(sys.argv[2]).resolve()
        details = {}
        current = fingerprint(details)
        if current != sys.argv[3]:
            print('Build inputs changed during compilation; not caching this build.', file=sys.stderr)
            return 0
        record = dict(app=str(app), fingerprint=current, inputs=details, identity=subprocess.check_output(['bash', str(ROOT / 'Scripts/internal/signed-code-identity.sh'), str(app)]).decode())
        temporary = CACHE.with_suffix('.tmp')
        temporary.write_text(json.dumps(record))
        temporary.replace(CACHE)
    return 0


if __name__ == '__main__':
    try:
        sys.exit(main())
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        if sys.argv[1] != 'read':
            print(f'Build cache {sys.argv[1]} failed: {error}', file=sys.stderr)
            if isinstance(error, subprocess.CalledProcessError) and error.output:
                print(error.output.decode(errors='replace').rstrip(), file=sys.stderr)
        sys.exit(1)
