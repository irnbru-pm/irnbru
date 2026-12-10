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
    for label, tag, requirement, expected_error in [
        ("pour", "arm64_big_sur", 'xcode: ["999.0", :build]', None),
        ("pour-dotted", "arm64_big_sur", 'xcode: ["999.0", :build]', None),
        ("runtime", "arm64_big_sur", 'xcode: "999.0"', "requires Xcode >= 999.0"),
        ("macos", "arm64_big_sur", "maximum_macos: :big_sur", "requires macOS <= 11"),
        ("source", "catalina", 'xcode: ["999.0", :build]', "formula platform requirements require review"),
    ]:
        formula = work / "tool.rb"
        formula.write_text(f'''class Tool < Formula
  url "https://example.com/tool-1.0.tar.gz"
  sha256 "{'0' * 64}"
  bottle do
    root_url "https://example.com/bottles"
    sha256 {tag}: "{digest}"
  end
  depends_on {requirement}
  def install
    raise "source install invoked"
  end
end
''')
        dest = work / label
        name = "formula.example.tap.tool" if label == "pour-dotted" else "example/tap/tool"
        result = subprocess.run([bru, "tap", "preview", name, formula, archive, dest],
                                capture_output=True, text=True, timeout=60)
        if expected_error is None:
            assert result.returncode == 0, result.stderr
            assert (dest / "keg/bin/other").read_bytes() == data
        else:
            assert result.returncode and expected_error in result.stderr, result.stderr
            assert not dest.exists()
        print(label, "passed")
