#!/usr/bin/env python3
"""Verify the bundled PEP 517 interpreter's actual Seatbelt restrictions."""
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
tools = Path("/Applications/IrnBru.app/Contents/Helpers/FormulaRuby.app/Contents/Resources/python")
python = tools / "bin/python3.13"
profile = ROOT / "Native/bru/src/tap/python/build.sb"
with tempfile.TemporaryDirectory() as temp:
    root = Path(temp).resolve()
    paths = {key: root / key for key in ("WORK", "KEG", "INPUTS", "ARCHIVE")}
    for path in paths.values():
        path.mkdir()
    canary = root / "private"
    canary.write_text("private")
    inputs = paths["INPUTS"] / "verified"
    inputs.write_text("verified")
    paths.update(PYTHON=python, TOOLS=tools, SIGNAL=root / "signal")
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
