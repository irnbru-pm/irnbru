#!/usr/bin/env python3
"""Exercise setup's directory rejection without root or changing system paths."""
import ast
import os
import pathlib
import subprocess
import tempfile

script = pathlib.Path(__file__).with_name('install-cli.sh').read_text()
source = script.split("python3 - <<'PY'\n", 1)[1].rsplit('\nPY', 1)[0]
module = ast.parse(source)
# Run the actual safety check, without executing the privileged setup body.
function = next(n for n in module.body if isinstance(n, ast.FunctionDef) and n.name == 'directory')
namespace = {}
exec('import pathlib, stat, subprocess', namespace)
exec(compile(ast.Module(body=[function], type_ignores=[]), '<directory>', 'exec'), namespace)
with tempfile.TemporaryDirectory() as temporary:
    root = pathlib.Path(temporary)
    link = root/'redirect'
    link.symlink_to('/private/etc')
    for path in (link, root):
        try:
            namespace['directory'](path)
        except SystemExit:
            pass
        else:
            raise AssertionError(f'Accepted unsafe ancestor: {path}')
namespace['directory'](pathlib.Path('/private/etc'))
print('Rejected symlink and user-owned ancestors; accepted protected system ancestor.')

# Exercise migration and refusal using the installer's actual link checks.
start = source.index("link = prefix/'bin/bru'")
end = source.index("path_file =", start)
check_link = compile(source[start:end], '<command-link>', 'exec')
with tempfile.TemporaryDirectory() as temporary:
    prefix = pathlib.Path(temporary)
    (prefix/'bin').mkdir()
    bundled = prefix/'IrnBru.app/Contents/MacOS/bru'
    link = prefix/'bin/bru'
    namespace = {'prefix': prefix, 'source': bundled, 'os': os}
    exec(check_link, namespace)
    for target in (str(bundled), '../pkg/bru/' + 'a' * 64 + '/bru', '../cli/' + 'b' * 64 + '/bru'):
        link.symlink_to(target)
        exec(check_link, namespace)
        link.unlink()
    for target in ('/tmp/bru', '../pkg/bru/invalid/bru'):
        link.symlink_to(target)
        try:
            exec(check_link, namespace)
        except SystemExit:
            pass
        else:
            raise AssertionError(f'Accepted unrelated command link: {target}')
        link.unlink()
    link.write_text('unrelated executable')
    try:
        exec(check_link, namespace)
    except SystemExit:
        pass
    else:
        raise AssertionError('Accepted unrelated executable')
print('Accepted bundled and legacy CLI links; rejected unrelated commands.')
