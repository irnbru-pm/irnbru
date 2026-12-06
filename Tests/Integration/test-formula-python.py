#!/usr/bin/env python3
"""Verify the bundled PEP 517 interpreter's actual Seatbelt restrictions."""
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
app = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else Path("/Applications/IrnBru.app")
tools = app / "Contents/Helpers/FormulaRuby.app/Contents/Resources/python"
python = tools / "bin/python3.13"
profile = ROOT / "Native/bru/src/tap/python/build.sb"
with tempfile.TemporaryDirectory() as temp:
    root = Path(temp).resolve()
    paths = {"WORK": root / "python-work", "KEG": root / "keg", "INPUTS": root / "python-inputs",
             "ARCHIVE": root / "archive"}
    for path in paths.values():
        path.mkdir()
    canary = root / "private"
    canary.write_text("private")
    inputs = paths["INPUTS"] / "verified"
    inputs.write_text("verified")
    signal = root / "requests/python-options"
    signal.parent.mkdir()
    paths.update(PYTHON=python, TOOLS=tools, SIGNAL=signal)
    args = ["/usr/bin/sandbox-exec"]
    for key, value in paths.items():
        args.extend(["-D", f"{key}={value}"])
    probe = """
import os, socket, sys
from pathlib import Path
def blocked(action):
    try:
        action()
    except PermissionError:
        return
    raise AssertionError("operation unexpectedly permitted")
work, keg, inputs, private = map(Path, sys.argv[1:])
assert inputs.read_text() == "verified"
(work / "built").write_text("wheel")
(keg / "installed").write_text("package")
blocked(lambda: private.read_bytes())
blocked(lambda: private.write_text("changed"))
blocked(lambda: inputs.write_text("changed"))
blocked(lambda: socket.socket().bind(("127.0.0.1", 0)))
blocked(os.fork)
"""
    subprocess.run([*args, "-f", profile, python, "-IBS", "-c", probe, paths["WORK"],
                    paths["KEG"], inputs, canary], check=True, env={})
    # A second distribution exports a command with a different name from the formula.
    signal.write_text('{"selected":[],"system_site_packages":false,"link_manpages":true}')
    (paths["ARCHIVE"] / "sample.py").write_text('def main(): return 0\n')
    (paths["ARCHIVE"] / "pyproject.toml").write_text("""
[build-system]
requires = ["flit_core>=3.11,<4"]
build-backend = "flit_core.buildapi"
[project]
name = "sample"
version = "1.0"
description = "Sandbox fixture"
[project.scripts]
other-command = "sample:main"
""")
    subprocess.run([*args, "-f", profile, python, "-IBS", tools / "build.py", root, "formula.example.tap.sample"],
                   input='{"count":0,"store":"formula.example.tap.sample"}', text=True, check=True, env={})
    launcher = paths["KEG"] / "bin/other-command"
    assert launcher.readlink() == Path("../libexec/bin/other-command")
    assert "formula.example.tap.sample/libexec/bin/python" in launcher.read_text().splitlines()[0]
    assert "include-system-site-packages = false" in (paths["KEG"] / "libexec/pyvenv.cfg").read_text()
