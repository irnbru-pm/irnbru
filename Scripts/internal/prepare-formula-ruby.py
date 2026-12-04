#!/usr/bin/env python3
"""Package the pinned arm64 interpreter and standard library for the formula sandbox."""
import hashlib
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tarfile
import tempfile

ROOT = Path(__file__).resolve().parents[2]
PIN = json.loads((ROOT/"Native/bru/src/tap/ruby-pin.json").read_bytes())


def verify_archive(stream):
    digest = hashlib.sha256()
    for chunk in iter(lambda: stream.read(1024 * 1024), b""):
        digest.update(chunk)
    if digest.hexdigest() != PIN["sha256"]:
        raise ValueError("unexpected portable Ruby archive digest")
    stream.seek(0)


def archive_path():
    filename = f"portable-ruby-{PIN['version']}.arm64_big_sur.bottle.tar.gz"
    cache = ROOT/"Build/formula-ruby-cache"
    cache.mkdir(parents=True, exist_ok=True)
    for candidate in (cache/filename, Path.home()/"Library/Caches/Homebrew"/filename):
        if candidate.is_file():
            return candidate
    with tempfile.TemporaryDirectory(dir=cache) as tmp:
        path = Path(tmp)/filename
        repo = "homebrew/core/portable-ruby"
        curl = ["/usr/bin/curl", "-q", "-fsSL", "--proto", "=https", "--proto-redir", "=https", "--max-time", "180"]
        token = json.loads(subprocess.check_output([*curl, f"https://ghcr.io/token?service=ghcr.io&scope=repository:{repo}:pull"]))["token"]
        subprocess.run([*curl, "-H", "Authorization: Bearer " + token, "-o", path,
                        f"https://ghcr.io/v2/{repo}/blobs/sha256:{PIN['sha256']}"], check=True)
        with path.open("rb") as stream:
            verify_archive(stream)
        path.replace(cache/filename)
    return cache/filename


def build(bundle, identity):
    resources = bundle/"Contents/Resources"
    binary = bundle/"Contents/MacOS/ruby"
    prefix = f"portable-ruby/{PIN['version']}/"
    library = prefix + f"lib/ruby/{PIN['abi']}/"
    # Only Ruby source data, license/provenance and the single interpreter are shipped.
    with tempfile.TemporaryFile() as snapshot:
        with archive_path().open("rb") as source:
            shutil.copyfileobj(source, snapshot)
        snapshot.seek(0)
        verify_archive(snapshot)
        with tarfile.open(fileobj=snapshot) as archive:
            for member in archive:
                if member.name == prefix + "bin/ruby":
                    dest = binary
                elif member.name.startswith(library) and member.name.endswith(".rb"):
                    dest = resources/"stdlib"/member.name.removeprefix(library)
                elif member.name in (prefix + "COPYING", prefix + "COPYING.ja", prefix + "sbom.spdx.json"):
                    dest = resources/Path(member.name).name
                else:
                    continue
                if not member.isfile() or ".." in Path(member.name).parts or not dest.is_relative_to(bundle):
                    raise ValueError(f"unexpected Ruby archive member: {member.name}")
                dest.parent.mkdir(parents=True, exist_ok=True)
                with archive.extractfile(member) as src, dest.open("xb") as out:
                    shutil.copyfileobj(src, out)
    binary.chmod(0o755)
    (bundle/"Contents/Info.plist").write_bytes(plistlib.dumps(dict(
        CFBundleIdentifier="dev.mxcl.irnbru.formula-ruby", CFBundlePackageType="APPL",
        CFBundleExecutable="ruby", CFBundleVersion=PIN["version"], CFBundleShortVersionString=PIN["version"],
        IrnBruRubyArchive=PIN["sha256"])))
    subprocess.run(["/usr/bin/codesign", "--force", "--sign", identity, "--options", "runtime", "--timestamp", bundle], check=True)
    requirement = (ROOT/"Native/bru/src/tap/ruby-requirement.txt").read_text().strip().format(**PIN)
    subprocess.run(["/usr/bin/codesign", "--verify", "--strict", "-R=" + requirement, bundle], check=True)


if __name__ == "__main__":
    destination = Path(sys.argv[1])
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=destination.parent) as tmp:
        staged = Path(tmp)/"FormulaRuby.app"
        build(staged, sys.argv[2])
        if destination.exists():
            shutil.rmtree(destination)
        staged.rename(destination)
