#!/usr/bin/env python3
"""Exercise npm from selected core kegs under its build-time sandbox."""
import ctypes
import io
import os
import json
import hashlib
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile

ROOT = Path(__file__).resolve().parents[2]
app = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else Path("/Applications/IrnBru.app")
assert not (app / "Contents/Helpers/FormulaRuby.app/Contents/Resources/node").exists()
with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    prepared = Path(os.environ.get("IRNBRU_PREPARED_TEST_ROOT", root / "prepared")).resolve()
    if not (prepared / "plan.json").exists():
        subprocess.run([app / "Contents/Library/PrivilegedHelperTools/bru-prepare", prepared, "node"], check=True)
    generations = json.loads((prepared / "plan.json").read_bytes())["generations"]
    def keg(name):
        return prepared / "pkg" / name / generations[name]
    selected = set()
    def visit(name):
        if name in selected:
            return
        selected.add(name)
        manifest = json.loads(Path(str(keg(name)) + ".json").read_bytes())
        for dep in json.loads(manifest["identity"])["dependencies"]:
            visit(dep["name"])
    visit("node")
    tools = keg("node")
    node = tools / "bin/node"
    libs = [keg(name) / "lib" for name in sorted(selected) if (keg(name) / "lib").is_dir()]
    paths = {key: root / key for key in ["ARCHIVE", "WORK", "REPLIES"]}
    for path in paths.values():
        path.mkdir()
    private = root / "private"
    private.write_text("private")
    profile = (ROOT / "Native/bru/src/tap/npm/build.sb").read_text()
    for key, value in dict(paths, TOOLS=tools, NODE=node).items():
        profile = profile.replace(f'(param "{key}")', json.dumps(str(value)))
    for lib in libs:
        profile += f"\n(allow file-read* file-map-executable (subpath {json.dumps(str(lib))}))"
    # Apply Seatbelt, then exec Node directly as the shipping worker does.
    sandbox_init = ctypes.CDLL("/usr/lib/libsandbox.dylib").sandbox_init
    def confine():
        if sandbox_init(profile.encode(), 0, None) != 0:
            os._exit(1)
    args = [node, "--jitless", "--no-addons"]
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
                   env={"OPENSSL_CONF": "/dev/null", "DYLD_LIBRARY_PATH": os.pathsep.join(map(str, libs))},
                   preexec_fn=confine, check=True)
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
