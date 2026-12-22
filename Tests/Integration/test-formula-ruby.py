#!/usr/bin/env python3
"""Exercise the shipped interpreter, sandbox and signed worker's release pin."""
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
app = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else Path("/Applications/IrnBru.app")
tap = ROOT / "Native/bru/src/tap"
pin = json.loads((tap / "ruby-pin.json").read_bytes())
installed = app / "Contents/Helpers/FormulaRuby.app"
# The daemon runs a copy of bru-prepare as _irnbru_prepare.
# Test the installed layout even when this probe runs as the bundle owner.
for directory in (app, app / "Contents", installed.parent):
    assert directory.stat().st_mode & 0o001, f"worker cannot traverse {directory}"
for path in (installed, *installed.rglob("*")):
    required = 0o005 if path.is_dir() or path.stat().st_mode & 0o100 else 0o004
    assert path.stat().st_mode & required == required, f"worker cannot copy or execute {path}"

library = installed / "Contents/Resources/stdlib"
binary = installed / "Contents/MacOS/ruby"
command = ["/usr/bin/sandbox-exec", "-D", f"RUBY={binary}", "-D", f"RUBY_STDLIB={library}",
           "-p", (tap / "resolve.sb").read_text(), binary, "--disable=gems,rubyopt", "-I", library, "-I", library/pin["arch"]]
with tempfile.TemporaryDirectory() as temp:
    work = Path(temp).resolve()
    canary = work / "canary"
    canary.write_text("private")
    probe = """
require 'json'
require 'digest'
require 'socket'
def version = RUBY_VERSION
def denied
  yield
  false
rescue Errno::EPERM, Errno::EACCES
  true
end
puts JSON.generate([version, Digest::SHA256.hexdigest('abc'),
  denied { File.read(ARGV[0]) }, denied { File.write(ARGV[1], 'unexpected') },
  denied { Process.spawn('/usr/bin/true') }, denied { TCPServer.new('127.0.0.1', 0) }])
"""
    result = subprocess.check_output([*command, "-e", probe, canary,
                                      work / "created"], env={}, text=True)
    assert json.loads(result) == [pin["version"],
        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", True, True, True, True], result
    assert not (work / "created").exists()

    sdks = Path("/Library/Developer/CommandLineTools/SDKs")
    if (sdks / "MacOSX.sdk/SDKSettings.json").is_file():
        sdk_probe = """
settings = File.join(ARGV.fetch(0), 'MacOSX.sdk', 'SDKSettings.json')
abort unless Dir.children(ARGV[0]).include?('MacOSX.sdk') && !File.binread(settings).empty?
abort if File.writable?(settings)
"""
        subprocess.run([*command, "-e", sdk_probe, sdks], env={}, check=True)

    contents = work / "IrnBru.app/Contents"
    worker = contents / "Library/PrivilegedHelperTools/bru-prepare"
    worker.parent.mkdir(parents=True)
    shutil.copy2(installed.parents[1] / worker.relative_to(contents), worker)
    bundle = contents / "Helpers/FormulaRuby.app"
    bundle.parent.mkdir()
    # Child diagnostics must not precede the worker's attribution header.
    name = "formula.hashicorp.tap.terraform"
    result = subprocess.run([worker, work / "missing", name], capture_output=True, text=True)
    assert result.returncode and result.stderr.startswith(f"Affected packages: {name}\n"), result.stderr
    assert "unable to copy" in result.stderr, result.stderr
    shutil.copytree(installed, bundle)
    with (bundle / "Contents/Resources/stdlib/json.rb").open("a") as stream:
        stream.write("\n# modified after signing\n")
    result = subprocess.run([worker, work / "output", name],
                            capture_output=True, text=True)
    assert result.returncode and result.stderr.startswith(f"Affected packages: {name}\n"), result.stderr
    assert "signature or release pin mismatch" in result.stderr, result.stderr
    assert not (work / "output/plan.json").exists()
print("Bundled Ruby, sandbox denials and modified-library rejection verified.")
