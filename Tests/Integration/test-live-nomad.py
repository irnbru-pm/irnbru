#!/usr/bin/env python3
"""Check an approved Nomad installation and replay a rewritten tap with the installed CLI."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[2]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("formula", type=Path)
parser.add_argument("release", type=Path)
parser.add_argument("--brew", default="brew")
args = parser.parse_args()
prefix = Path("/opt/bru")
bru = prefix / "bin/bru"
store = "formula.hashicorp.tap.nomad"

def digest(path):
    with path.open("rb") as stream:
        result = hashlib.sha256()
        for chunk in iter(lambda: stream.read(1 << 20), b""):
            result.update(chunk)
        return result.hexdigest()

before = digest(bru)
source = args.formula.read_text()
with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp).resolve()
    archive = work / "archive"
    archive.mkdir()
    with zipfile.ZipFile(args.release) as package, package.open("nomad") as member:
        with (archive / "nomad").open("xb") as binary:
            shutil.copyfileobj(member, binary)
    (archive / "nomad").chmod(0o755)
    env = dict(HOME=os.environ["HOME"], PATH="/usr/bin:/bin", HOMEBREW_DEVELOPER="1",
               HOMEBREW_NO_AUTO_UPDATE="1", HOMEBREW_NO_ANALYTICS="1")
    request = dict(source=source, owner="hashicorp", name="nomad", work=str(work),
                   opt_store=store, members={}, install=True, digest_files=True)
    reference = subprocess.check_output([args.brew, "ruby", ROOT / "Tests/Integration/homebrew-reference.rb"],
                                        input=json.dumps(request), text=True, env=env, timeout=90)
    model = json.loads(reference.splitlines()[-1])
    assert model["sha256"] == digest(args.release)
    rewritten = source.replace('bin.install "nomad"', 'Dir.children(buildpath).sort.each { |leaf| bin.install leaf if leaf == name }')
    assert rewritten != source
    altered = work / "rewritten.rb"
    altered.write_text(rewritten)
    outputs = [prefix, prefix / "opt" / store]
    for label, fixture in (("original", args.formula), ("rewrite", altered)):
        preview = work / label
        subprocess.run([bru, "tap", "preview", "hashicorp/tap/nomad", fixture, args.release, preview],
                       check=True, timeout=90)
        outputs.append(preview / "keg")
    files = model["files"]
    assert set(files) == {"bin/nomad", "etc/bash_completion.d/nomad", "share/zsh/site-functions/_nomad",
                          "share/fish/vendor_completions.d/nomad.fish"}
    for relative, expected in files.items():
        for directory in outputs:
            path = directory / relative
            assert digest(path) == expected["sha256"], path
            assert bool(path.stat().st_mode & 0o111) == expected["executable"], path
        print(relative, expected["sha256"])
    blocked = work / "forbidden.rb"
    blocked.write_text(source.replace('bin.install "nomad"', 'Process.spawn("/usr/bin/true")'))
    denial = subprocess.run([bru, "tap", "preview", "hashicorp/tap/nomad", blocked, args.release, work / "denied"],
                            capture_output=True, text=True, timeout=90)
    assert denial.returncode and "Operation not permitted" in denial.stderr, denial.stderr
    assert not (work / "denied/keg").exists()
    assert digest(bru) == before
    subprocess.run([prefix / "bin/nomad", "version"], check=True)
    print("Installed formula and rewritten formula match Homebrew. bru SHA-256", before)
