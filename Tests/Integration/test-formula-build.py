#!/usr/bin/env python3
"""Exercise repeated source build commands with the preparation worker's real Seatbelt."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile

worker = Path(sys.argv[1]).resolve()
provider = worker.parents[2] / "Helpers/FormulaRuby.app/Contents/Resources/brew/Library/Homebrew/cmake/trap_fetchcontent_provider.cmake"
with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    job, output = root / "job", root / "output"
    tool = output / "prepare-example"
    tool.mkdir(parents=True)
    for directory in ("build-work", "archive", "keg", "go-proxy"):
        (job / directory).mkdir(parents=True)
    secret = root / "private"
    secret.write_text("private")
    (job / "archive/input").write_text("from source")
    def run(*scripts):
        messages = [{"example": str(tool)}]
        for script in scripts:
            messages.append({"cwd": ".", "argv": ["sh", "-ec", script, "build", str(secret), str(job / "keg"), str(provider.resolve())], "env": {}})
        return subprocess.run([worker, "--tap-build", job, output, provider.resolve()],
                              input="".join(json.dumps(m) + "\n" for m in messages),
                              text=True, capture_output=True, timeout=30)
    completed = run('cat input > "$2/first"', 'test -z "${USER:-}"; cat input > "$2/second"')
    assert completed.returncode == 0 and completed.stdout == "..", completed
    assert (job / "build-work/prefix/second").read_text() == "from source"
    assert not list((job / "keg").iterdir())
    if Path("/Library/Developer/CommandLineTools/usr/bin/clang++").is_file():
        (job / "archive/probe.cc").write_text("#include <iostream>\nint main() { std::cout << 42; }\n")
        compiled = run('test "$(xcrun --find clang++)" = "$DEVELOPER_DIR/usr/bin/clang++"; '
                       'c++ probe.cc -o probe; test "$(./probe)" = 42')
        assert compiled.returncode == 0, compiled
    assert run('grep -q SET_DEPENDENCY_PROVIDER "$3"').returncode == 0
    assert run('cat "$1"').returncode
    assert run('echo unexpected > "$1"').returncode
    assert secret.read_text() == "private"

# The Ruby formula must see build output at its original relative path, including
# dot directories. An empty glob otherwise lets a broken transfer pass publication.
import hashlib
import io
import tarfile

with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    source = root / "example-1.0.tgz"
    with tarfile.open(source, "w:gz") as tar:
        script = b"#!/bin/sh\nset -eu\nmkdir -p .build/bin\nprintf '#!/bin/sh\\necho built\\n' > .build/bin/example\nchmod +x .build/bin/example\n"
        entry = tarfile.TarInfo("src/build.sh")
        entry.size = len(script)
        tar.addfile(entry, io.BytesIO(script))
    formula = root / "example.rb"
    formula.write_text(f'''class Example < Formula
  desc "Build dependency test"
  homepage "https://example.org/"
  url "https://example.org/example-1.0.tgz"
  sha256 "{hashlib.sha256(source.read_bytes()).hexdigest()}"
  depends_on "unused-example" => :optional
  depends_on "go" => :build
  def install
    system "sh", "build.sh"
    system "go", "version"
    prefix.install Dir[".build/*"]
  end
end''')
    bru = worker.parents[2] / "MacOS/bru"
    subprocess.run([bru, "tap", "preview", "example/tools/example", formula, source, root / "out"],
                   check=True, timeout=300)
    assert subprocess.check_output([root / "out/keg/bin/example"], text=True).strip() == "built"
