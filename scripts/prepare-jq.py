#!/usr/bin/env python3
"""Build-time only: verify pinned bottles, relocate a closed runtime, seal a manifest."""
import hashlib, json, os, pathlib, shutil, stat, subprocess, tempfile
ROOT = pathlib.Path(__file__).resolve().parent.parent
os.chdir(ROOT)
DEST = ROOT / 'build/catalog/jq'
def run(*args):
    return subprocess.check_output(args, stderr=subprocess.STDOUT, env={**os.environ, 'LC_ALL': 'C'}).decode()
with tempfile.TemporaryDirectory(prefix='jq-prepare-', dir=ROOT/'build') as temporary:
    source = pathlib.Path(temporary)/'input'
    run('cargo', 'run', '--locked', '--manifest-path', 'Tools/PackagePlan/Cargo.toml', '--bin', 'prepare-jq', '--', str(source))
    plan = json.loads((source/'plan.json').read_text())
    output = pathlib.Path(temporary)/'output'
    output.mkdir()
    # The reviewed jq runtime needs exactly these three Mach-O files, plus notices/docs.
    payload = {'jq/bin/jq': 'jq', 'jq/lib/libjq.1.dylib': 'lib/libjq.1.dylib',
               'oniguruma/lib/libonig.5.dylib': 'lib/libonig.5.dylib',
               'jq/COPYING': 'share/licenses/jq/COPYING',
               'oniguruma/COPYING': 'share/licenses/oniguruma/COPYING',
               'jq/share/man/man1/jq.1': 'share/man/man1/jq.1'}
    natives = list(payload.values())[:3]
    for origin, destination in payload.items():
        path = source/origin
        assert path.resolve().is_relative_to(source.resolve()) and path.is_file(), origin
        target = output/destination
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(path, target)
        target.chmod(0o755 if destination in natives else 0o644)
    for name in natives:
        path = output/name
        libraries = [line.strip().split(' (')[0] for line in run('/usr/bin/otool', '-L', str(path)).splitlines()[1:]]
        for library in libraries:
            if library.startswith('/usr/lib/'): continue
            basename = pathlib.PurePosixPath(library).name
            assert basename in ['libjq.1.dylib', 'libonig.5.dylib'] and library.startswith('@@HOMEBREW_'), library
            relative = '@loader_path/' + ('lib/' if name == 'jq' else '') + basename
            run('/usr/bin/install_name_tool', '-change', library, relative, str(path))
        if name != 'jq':
            run('/usr/bin/install_name_tool', '-id', '@loader_path/'+path.name, str(path))
        assert 'LC_RPATH' not in run('/usr/bin/otool', '-l', str(path)), name
        run('/usr/bin/codesign', '--force', '--sign', '-', str(path))
        run('/usr/bin/codesign', '--verify', '--strict', str(path))
        assert run('/usr/bin/lipo', '-archs', str(path)).strip() == 'arm64'
        for line in run('/usr/bin/otool', '-L', str(path)).splitlines()[1:]:
            dependency = line.strip().split(' (')[0]
            assert dependency.startswith('/usr/lib/') or dependency.startswith('@loader_path/'), dependency
    # Verify normal execution from an arbitrary directory before sealing the bytes.
    assert run(str(output/'jq'), '-n', '2 + 2').strip() == '4'
    assert run(str(output/'jq'), '-nr', '"abc" | test("^a")').strip() == 'true'
    (output/'provenance.json').write_text(json.dumps(plan, sort_keys=True, separators=(',', ':')))
    files = []
    for p in sorted(output.rglob('*')):
        if p.is_dir(): continue
        info=p.lstat(); assert stat.S_ISREG(info.st_mode) and info.st_nlink == 1
        data=p.read_bytes(); name=p.relative_to(output).as_posix()
        files.append(dict(path=name, digest=hashlib.sha256(data).hexdigest(), size=len(data), executable=name in natives, native=name in natives))
    version=next(p['version'] for p in plan['packages'] if p['name']=='jq')
    data=json.dumps(dict(format=1, version=version, files=files),sort_keys=True,separators=(',', ':')).encode()
    digest=hashlib.sha256(data).hexdigest()
    DEST.parent.mkdir(parents=True,exist_ok=True)
    if DEST.exists(): shutil.rmtree(DEST)
    shutil.copytree(output, DEST)
    (DEST.parent/'jq-manifest.json').write_bytes(data)
    (ROOT/'Sources/AV5Installation/GeneratedJQCatalog.swift').write_text(
        '// Generated from reviewed Homebrew bottles by scripts/prepare-jq.py.\n'
        'public enum JQCatalog {\n'
        f'    public static let digest = "{digest}"\n'
        f'    public static let version = "{version}"\n'
        f'    public static let size = {sum(f["size"] for f in files)}\n'
        '    public static var candidate: Catalog { Catalog(digest: digest, version: version, size: size) }\n}\n')
print(f'Prepared jq {version}: {digest}')
