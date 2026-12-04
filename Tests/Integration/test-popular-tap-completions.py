#!/usr/bin/env python3
"""Compare real Homebrew installs with single-binary vendor release preparations.

Pass one or more worker output directories containing the requested packages.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("outputs", nargs="+", type=Path)
parser.add_argument("--formula", action="append", help="pin to check (repeatable, defaults to Bun, Flux and Stripe)")
args = parser.parse_args()
archives = json.loads((ROOT / "Sources/IrnBruInstallation/PopularArchives.json").read_bytes())
brew = shutil.which("brew")
if not brew:
    parser.error("Homebrew is required on PATH")

for name in args.formula or ("bun", "flux", "stripe"):
    pin = archives[name]
    kegs = [out / "pkg" / pin["store"] / pin["version"] for out in args.outputs]
    keg = next((path for path in kegs if path.is_dir()), None)
    if keg is None:
        parser.error(f"missing prepared {name} {pin['version']}")
    with tempfile.TemporaryDirectory() as temp:
        work = Path(temp).resolve()
        archive = work / "archive"
        archive.mkdir()
        shutil.copy2(keg / "bin" / name, archive / name)
        request = dict(name=name, owner=pin["qualified"].split("/")[0], work=str(work),
                       source=(ROOT / f"Native/bru/src/tap/popular/{name}.rb").read_text(),
                       members={}, real_completions=any("run" in op or "file_command" in op for op in pin["operations"]),
                       digest_files=True, install=True)
        env = {"HOME": os.environ["HOME"], "PATH": "/usr/bin:/bin", "HOMEBREW_DEVELOPER": "1",
               "HOMEBREW_LOGS": str(work / "logs"), "HOMEBREW_NO_AUTO_UPDATE": "1", "HOMEBREW_NO_ANALYTICS": "1"}
        output = subprocess.check_output([brew, "ruby", ROOT / "Tools/TapDSL/reference.rb"],
                                        input=json.dumps(request), text=True, env=env, timeout=90)
        files = json.loads(output.splitlines()[-1])["files"]
        actual = {str(path.relative_to(keg)) for path in keg.rglob("*") if not path.is_dir()}
        if actual != files.keys():
            raise ValueError(f"{name}: differing file set: {actual ^ files.keys()}")
        for relative, expected in files.items():
            path = keg / relative
            if "symlink" in expected:
                target = (work / "keg" / relative).resolve().relative_to(work / "keg")
                if not path.is_symlink() or path.resolve() != (keg / target).resolve():
                    raise ValueError(f"{name}: differing link {relative}")
            else:
                with path.open("rb") as stream:
                    digest = hashlib.file_digest(stream, "sha256").hexdigest()
                if digest != expected["sha256"] or bool(path.stat().st_mode & 0o111) != expected["executable"]:
                    raise ValueError(f"{name}: differing contents or permissions for {relative}")
        print(f"{name} {pin['version']}: {len(files)} files match Homebrew", flush=True)
