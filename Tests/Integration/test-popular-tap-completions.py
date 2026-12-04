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
import tarfile
import zipfile
import urllib.request

ROOT = Path(__file__).resolve().parents[2]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("outputs", nargs="+", type=Path)
parser.add_argument("--formula", action="append", help="pin to check (repeatable, defaults to Bun, Flux and Stripe)")
parser.add_argument("--generic", action="store_true", help="check the generic runner output for each qualified formula")
parser.add_argument("--release", action="append", default=[], metavar="NAME=PATH",
                    help="stage the reviewed literal archive members from a checksummed release")
args = parser.parse_args()
releases = {}
for item in args.release:
    name, sep, path = item.partition("=")
    if not sep or not name or name in releases:
        parser.error("expected one NAME=PATH per release")
    releases[name] = Path(path)
archives = json.loads((ROOT / "Sources/IrnBruInstallation/PopularArchives.json").read_bytes())
references = json.loads((ROOT / "Tests/Integration/homebrew-completion-references.json").read_bytes())
brew = shutil.which("brew")
if not brew:
    parser.error("Homebrew is required on PATH")

def stage_release(path, archive, pin):
    with path.open("rb") as stream:
        if path.stat().st_size != pin["size"] or hashlib.file_digest(stream, "sha256").hexdigest() != pin["sha256"]:
            raise ValueError(f"unexpected release {path}")
    zipped = zipfile.is_zipfile(path)
    with (zipfile.ZipFile(path) if zipped else tarfile.open(path)) as bundle:
        wrapper = None
        if zipped:
            prefixes = {member.filename.partition("/")[0] if "/" in member.filename else None
                        for member in bundle.infolist()}
            if len(prefixes) == 1:
                wrapper = prefixes.pop()
        for entry in pin["files"]:
            relative = Path(entry["member"])
            if relative.is_absolute() or ".." in relative.parts:
                raise ValueError(f"invalid enrolled member {relative}")
            if zipped:
                member = bundle.getinfo(str(relative))
                source = bundle.open(member)
                mode = member.external_attr >> 16
            else:
                member = bundle.getmember(str(relative))
                if not member.isfile():
                    raise ValueError(f"expected regular release member {relative}")
                source = bundle.extractfile(member)
                mode = member.mode
            target = archive / (relative.relative_to(wrapper) if wrapper else relative)
            target.parent.mkdir(parents=True, exist_ok=True)
            with source, target.open("xb") as out:
                shutil.copyfileobj(source, out)
            target.chmod(mode & 0o777)


for name in args.formula or ("bun", "flux", "stripe"):
    reference = references.get(name)
    pin = reference or archives[name]
    store = "formula." + pin["qualified"].replace("/", ".") if args.generic else pin["store"]
    kegs = [out / "pkg" / store / pin["version"] for out in args.outputs]
    keg = next((path for path in kegs if path.is_dir()), None)
    if keg is None:
        parser.error(f"missing prepared {name} {pin['version']}")
    with tempfile.TemporaryDirectory() as temp:
        work = Path(temp).resolve()
        archive = work / "archive"
        archive.mkdir()
        if name in releases:
            stage_release(releases[name], archive, pin)
        else:
            shutil.copy2(keg / "bin" / name, archive / name)
        if reference:
            owner, tap, formula = pin["qualified"].split("/")
            url = f"https://raw.githubusercontent.com/{owner}/homebrew-{tap}/{pin['revision']}/Formula/{formula}.rb"
            with urllib.request.urlopen(url, timeout=30) as response:
                source = response.read().decode()
        else:
            source = (ROOT / f"Native/bru/src/tap/popular/{name}.rb").read_text()
        request = dict(name=name, owner=pin["qualified"].split("/")[0], work=str(work),
                       source=source, opt_store=store,
                       members={}, real_completions=bool(reference) or any("run" in op or "file_command" in op for op in pin["operations"]),
                       digest_files=True, install=True)
        env = {"HOME": os.environ["HOME"], "PATH": "/usr/bin:/bin", "HOMEBREW_DEVELOPER": "1",
               "HOMEBREW_LOGS": str(work / "logs"), "HOMEBREW_NO_AUTO_UPDATE": "1", "HOMEBREW_NO_ANALYTICS": "1"}
        output = subprocess.check_output([brew, "ruby", ROOT / "Tools/TapDSL/reference.rb"],
                                        input=json.dumps(request), text=True, env=env, timeout=90)
        files = json.loads(output.splitlines()[-1])["files"]
        for op in pin.get("operations", []):
            if "run" in op and files[op["to"]]["sha256"] == hashlib.sha256(b"").hexdigest():
                raise ValueError(f"{name}: Homebrew wrote an empty completion at {op['to']}")
        actual = {str(path.relative_to(keg)) for path in keg.rglob("*") if not path.is_dir() and path != keg / ".irnbru-receipt.json"}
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
                if reference and relative.startswith(("etc/", "share/")) and not path.stat().st_size:
                    raise ValueError(f"{relative}: empty completion")
                if digest != expected["sha256"] or bool(path.stat().st_mode & 0o111) != expected["executable"]:
                    raise ValueError(f"{name}: differing contents or permissions for {relative}")
        print(f"{name} {pin['version']}: {len(files)} files match Homebrew", flush=True)
