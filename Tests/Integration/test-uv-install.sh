#!/bin/bash
# Live signed installer. Approve uv and the two CPython versions in IrnBru.
set -euo pipefail
prefix=/opt/bru
uv=$prefix/bin/uv
if [[ -e $uv ]]; then
    if [[ $(readlink "$uv") != bru ]]; then "$prefix/bin/bru" upgrade uv; fi
else
    "$prefix/bin/bru" install uv
fi
for tool in uv uvx; do
    [[ $(readlink "$prefix/bin/$tool") == bru ]]
    vendor=$prefix/opt/uv/bin/$tool
    codesign --verify --strict -R="anchor apple generic and certificate leaf[subject.OU] = \"2DC432GLL2\" and identifier \"sh.astral.$tool\"" "$vendor"
    diff -u <("$vendor" --version) <("$prefix/bin/$tool" --version)
done
project=$(mktemp -d)
trap 'rm -r "$project"' EXIT
cd "$project"
export HOME="$project/home" UV_CACHE_DIR="$project/cache"
unset UV_PYTHON UV_PYTHON_INSTALL_DIR UV_PYTHON_DOWNLOADS UV_PYTHON_SEARCH_PATH UV_OFFLINE VIRTUAL_ENV XDG_DATA_HOME
mkdir "$HOME"
"$uv" python install 3.12 3.13
cat > probe.c <<'C'
#include <Python.h>
static struct PyModuleDef module = {PyModuleDef_HEAD_INIT, "probe", NULL, -1, NULL};
PyMODINIT_FUNC PyInit_probe(void) {return PyModule_Create(&module);}
C
for minor in 3.12 3.13; do
    echo "$minor" >.python-version
    "$uv" venv --offline "env-$minor"
    python="env-$minor/bin/python"
    version=$("$python" -c 'import platform; print(platform.python_version())')
    [[ $version == "$minor".* ]]
    root=$prefix/pkg/uv-python@$version/$version
    [[ $("$python" -c 'import sys, ssl, sqlite3; print(sys.base_prefix)') == "$root" ]]
    [[ $(stat -f '%u:%Lp' "$root/bin/python$minor") == 0:555 ]]
    [[ ! -w $root && ! -w $root/lib && -f $root/.irnbru-receipt.json ]]
    [[ $("$uv" run --offline -p "$version" python -c 'import sys; print(sys.base_prefix)') == "$root" ]]
    include=$("$python" -c 'import sysconfig; print(sysconfig.get_config_var("INCLUDEPY"))')
    [[ $include == "$root/"* ]]
    clang -bundle -undefined dynamic_lookup -I"$include" probe.c -o probe.so
    "$python" -c 'import probe'
    [[ $(otool -D "$root/lib/libpython$minor.dylib" | tail -1) == "$root/lib/libpython$minor.dylib" ]]
    before=$(stat -f %i "$root/bin/python$minor")
    "$uv" python install "$version"
    [[ $(stat -f %i "$root/bin/python$minor") == "$before" ]]
done
# Force a missing interpreter even on machines with system Pythons.
local_root=$("$uv" run --managed-python -p 3.12 python -c 'import sys; print(sys.base_prefix)')
[[ $local_root == "$(realpath "$HOME")/.local/share/uv/python/"* ]]
[[ $("$uv" run --offline -p 3.12 python -c 'import sys; print(sys.base_prefix)') == "$local_root" ]]
"$uv" run --offline -p 3.13 python -c 'import sys; sys.exit(37)' && exit 1 || [[ $? == 37 ]]
