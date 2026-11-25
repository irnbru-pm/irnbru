#!/usr/bin/env python3
"""Exercise setup's directory rejection without root or changing system paths."""
import ast
import os
import pathlib
import subprocess
import tempfile

script = pathlib.Path(__file__).with_name('install-cli.sh').read_text()
source = script.split("python3 -I - <<'PY'\n", 1)[1].rsplit('\nPY', 1)[0]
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
