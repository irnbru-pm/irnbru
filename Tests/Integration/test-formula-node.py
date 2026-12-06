#!/usr/bin/env python3
"""Exercise the signed npm builder and its actual filesystem and network policy."""
import io
import json
import hashlib
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile

ROOT = Path(__file__).resolve().parents[2]
app = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else Path("/Applications/IrnBru.app")
tools = app / "Contents/Helpers/FormulaRuby.app/Contents/Resources/node"
node = tools / "bin/node"
with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    paths = {key: root / key for key in ["ARCHIVE", "WORK", "REPLIES"]}
    for path in paths.values():
        path.mkdir()
    private = root / "private"
    private.write_text("private")
    args = ["/usr/bin/sandbox-exec"]
    for key, path in dict(paths, TOOLS=tools, NODE=node).items():
        args.extend(["-D", f"{key}={path}"])
    args.extend(["-f", ROOT / "Native/bru/src/tap/npm/build.sb", node, "--jitless", "--no-addons"])
    probe = """
const fs = require('node:fs'), assert = require('node:assert/strict')
const [private, work, archive] = process.argv.slice(1)
fs.writeFileSync(work + '/output', 'ok')
assert.throws(() => fs.readFileSync(private), {code:'EPERM'})
assert.throws(() => fs.writeFileSync(archive + '/unexpected','x'), {code:'EPERM'})
assert.equal(require('node:child_process').spawnSync('/usr/bin/true').error.code,'EPERM')
require('node:net').connect(443, '127.0.0.1').on('error', e => assert.equal(e.code, 'EPERM'))
"""
    subprocess.run([*args, "-e", probe, private, paths["WORK"], paths["ARCHIVE"]],
                   env={"OPENSSL_CONF": "/dev/null"}, check=True)
    package = {"name": "sandbox-example", "version": "1.0.0", "bin": {"example": "cli.js"},
               "scripts": {phase: "exit 91" for phase in ("prepare", "prepack", "install", "postinstall")}}
    archive = root / "package.tgz"
    with tarfile.open(archive, "w:gz") as tar:
        for name, data in [("package.json", json.dumps(package).encode()), ("cli.js", b"#!/usr/bin/env node\n")]:
            info = tarfile.TarInfo("package/" + name)
            info.size = len(data)
            tar.addfile(info, io.BytesIO(data))
    formula = root / "example.rb"
    formula.write_text(f'''class Example < Formula
  desc "Sandbox fixture"
  homepage "https://example.org"
  url "https://example.org/package-1.0.0.tgz"
  sha256 "{hashlib.sha256(archive.read_bytes()).hexdigest()}"
  depends_on "node"
  def install
    File.open("cli.js", "a") {{ |f| f.puts "// formula edit" }}
    system "npm", "install", *std_npm_args
    bin.install_symlink libexec/"bin/example"
  end
end''')
    out = root / "out"
    subprocess.run([app / "Contents/MacOS/bru", "tap", "preview", "example/tools/example",
                    formula, archive, out], check=True)
    command = out / "keg/bin/example"
    assert command.is_symlink() and command.read_text().endswith("// formula edit\n")
print("Verified sandbox denials, lifecycle suppression and packing the edited buildpath.")
