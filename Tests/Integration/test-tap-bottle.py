#!/usr/bin/env python3
"""Exercise tap bottle selection with the local bru and its signed Ruby."""
import hashlib
import io
import pathlib
import subprocess
import sys
import tarfile
import tempfile

bru = pathlib.Path(sys.argv[1]).resolve()
with tempfile.TemporaryDirectory() as temp:
    work = pathlib.Path(temp)
    archive = work / "tool.tar.gz"
    with tarfile.open(archive, "w:gz") as tar:
        data = b"bottled contents\n"
        entry = tarfile.TarInfo("tool/1.0/bin/other")
        entry.mode, entry.size = 0o755, len(data)
        tar.addfile(entry, io.BytesIO(data))
    digest = hashlib.sha256(archive.read_bytes()).hexdigest()
    for label, tag, requirement in [
        ("pour", "arm64_big_sur", '["8.0", :build]'),
        ("runtime", "arm64_big_sur", '"8.0"'),
        ("source", "catalina", '["8.0", :build]'),
    ]:
        formula = work / "tool.rb"
        formula.write_text(f'''class Tool < Formula
  url "https://example.com/tool-1.0.tar.gz"
  sha256 "{'0' * 64}"
  bottle do
    root_url "https://example.com/bottles"
    sha256 {tag}: "{digest}"
  end
  depends_on xcode: {requirement}
  def install
    raise "source install invoked"
  end
end
''')
        dest = work / label
        result = subprocess.run([bru, "tap", "preview", "example/tap/tool", formula, archive, dest],
                                capture_output=True, text=True, timeout=60)
        if label == "pour":
            assert result.returncode == 0, result.stderr
            assert (dest / "keg/bin/other").read_bytes() == data
        else:
            assert result.returncode and "formula platform requirements require review" in result.stderr, result.stderr
            assert not dest.exists()
        print(label, "passed")
