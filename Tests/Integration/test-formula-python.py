#!/usr/bin/env python3
"""Exercise mixin dispatch and a real versioned interpreter under Seatbelt."""
import hashlib
import io
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile

app = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else Path("/Applications/IrnBru.app")
bru = app / "Contents/MacOS/bru"
with tempfile.TemporaryDirectory() as temp:
    root = Path(temp).resolve()
    private = root / "private"
    private.write_text("private")
    project = {
        "tool": "#!/bin/sh\nexit 0\n",
        "sample.py": "def main(): return 0\n",
        "pyproject.toml": """
[build-system]
requires = ["flit_core>=3.11,<4"]
build-backend = "backend"
backend-path = ["."]
[project]
name = "sample"
version = "1.0"
description = "Sandbox fixture"
[project.scripts]
other-command = "sample:main"
""",
        "backend.py": f"""
import os, socket, sys
from pathlib import Path
from flit_core.buildapi import build_wheel
assert sys.version_info[:2] == (3, 12)
for operation in (lambda: Path({str(private)!r}).read_bytes(),
                  lambda: Path({str(private)!r}).write_text('changed'),
                  lambda: socket.socket().bind(('127.0.0.1', 0)), os.fork):
    try: operation()
    except PermissionError: continue
    raise RuntimeError('unexpected sandbox permission')
""",
    }
    archive = root / "source.tgz"
    with tarfile.open(archive, "w:gz") as tar:
        for name, source in project.items():
            body = source.encode()
            entry = tarfile.TarInfo("sample/" + name)
            entry.size = len(body)
            tar.addfile(entry, io.BytesIO(body))
    def install(label, deps, body):
        formula = root / (label + ".rb")
        formula.write_text(f'''class Example < Formula
          include Language::Python::Virtualenv
          desc "Python dispatch fixture"
          homepage "https://example.org"
          url "https://example.org/source-1.0.tgz"
          sha256 "{hashlib.sha256(archive.read_bytes()).hexdigest()}"
          {deps}
          def install
            {body}
          end
        end''')
        dest = root / label
        subprocess.run([bru, "tap", "preview", "example/tools/example", formula, archive, dest], check=True)
        return dest / "keg"

    plain = install("plain", "", 'bin.install "tool"')
    assert (plain / "bin/tool").is_file()
    dep = 'depends_on "python@3.12"'
    helper = install("helper", dep, "virtualenv_install_with_resources")
    assert (helper / "bin/other-command").readlink() == Path("../libexec/bin/other-command")
    assert (helper / "libexec/bin/python").readlink() == Path("/opt/bru/opt/python@3.12/bin/python3.12")
    assert (helper / "libexec/lib/python3.12/site-packages/sample.py").is_file()
    manual = install("manual", dep, '''
      system Formula["python@3.12"].opt_bin/"python3.12", "-m", "venv", "--without-pip", libexec
      system libexec/"bin/python", "-c", "import sys; assert sys.version_info[:2] == (3, 12)"
      bin.install "tool"
    ''')
    assert "include-system-site-packages = false" in (manual / "libexec/pyvenv.cfg").read_text()
    assert (manual / "libexec/bin/python").readlink() == Path("/opt/bru/opt/python@3.12/bin/python3.12")
    assert private.read_text() == "private"
print("Verified unused mixin, manual venv and isolated 3.12 virtualenv helper.")
