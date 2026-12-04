#!/usr/bin/env python3
"""Exercise the shipped interpreter, sandbox and signed worker's release pin."""
import json
from pathlib import Path
import runpy
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
checker = runpy.run_path(str(ROOT / "Scripts/check-tap-dsl"))
installed = checker["INSTALLED_RUNTIME"]
with tempfile.TemporaryDirectory() as temp, checker["pinned_runtime"]() as runtime:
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
    result = subprocess.check_output([*checker["ruby_command"](runtime), "-e", probe, canary,
                                      work / "created"], env={}, text=True)
    assert json.loads(result) == [checker["RUBY_PIN"]["version"],
        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", True, True, True, True], result
    assert not (work / "created").exists()

    contents = work / "IrnBru.app/Contents"
    worker = contents / "Library/PrivilegedHelperTools/bru-prepare"
    worker.parent.mkdir(parents=True)
    shutil.copy2(installed.parents[1] / worker.relative_to(contents), worker)
    bundle = contents / "Helpers/FormulaRuby.app"
    bundle.parent.mkdir()
    shutil.copytree(installed, bundle)
    with (bundle / "Contents/Resources/stdlib/json.rb").open("a") as stream:
        stream.write("\n# modified after signing\n")
    result = subprocess.run([worker, work / "output", "tap.hashicorp.terraform"],
                            capture_output=True, text=True)
    assert result.returncode and "signature or release pin mismatch" in result.stderr, result.stderr
    assert not (work / "output/plan.json").exists()
print("Bundled Ruby, sandbox denials and modified-library rejection verified.")
