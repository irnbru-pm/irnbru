"""Seal the build-time Node binary, bundled npm and licenses in FormulaRuby."""
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tarfile
import tempfile

ROOT = Path(__file__).resolve().parents[2]


def verify(stream, expected):
    digest = hashlib.sha256()
    for chunk in iter(lambda: stream.read(1024 * 1024), b""):
        digest.update(chunk)
    if digest.hexdigest() != expected:
        raise ValueError("unexpected Node distribution digest")


def package(resources, identity):
    pin = json.loads((ROOT / "Native/bru/src/tap/npm/runtime.json").read_bytes())
    cache = ROOT / "Build/formula-node-cache"
    cache.mkdir(exist_ok=True)
    archive = cache / pin["sha256"]
    if not archive.exists():
        with tempfile.TemporaryDirectory(dir=cache) as tmp:
            download = Path(tmp) / "download"
            subprocess.run(["/usr/bin/curl", "-q", "-fsSL", "--proto", "=https", "--proto-redir", "=https",
                            "--max-time", "180", "-o", download, pin["url"]], check=True)
            with download.open("rb") as stream:
                verify(stream, pin["sha256"])
            download.replace(archive)
    prefix = resources / "node"
    with archive.open("rb") as stream:
        verify(stream, pin["sha256"])
        stream.seek(0)
        with tarfile.open(fileobj=stream) as tar:
            for item in tar:
                rel = Path(*Path(item.name).parts[1:])
                if not item.isfile() or not (rel.as_posix() in {"bin/node", "LICENSE"}
                                              or rel.is_relative_to("lib/node_modules/npm")):
                    continue
                dest = prefix / rel
                dest.parent.mkdir(parents=True, exist_ok=True)
                with tar.extractfile(item) as source, dest.open("xb") as out:
                    shutil.copyfileobj(source, out)
    binary = prefix / "bin/node"
    binary.chmod(0o755)
    subprocess.run(["/usr/bin/codesign", "--force", "--sign", identity, "--options", "runtime",
                    "--timestamp", binary], check=True)
