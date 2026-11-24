#!/usr/bin/env python3
"""Fetch the exact signed Cloudflare CLI archive pinned by this app."""
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parent.parent
pin = json.loads((root / "Isotopes/cf-release.json").read_text())
target = root / "build/catalog/cf.tgz"
target.parent.mkdir(parents=True, exist_ok=True)


def matches(path):
    return (path.is_file() and path.stat().st_size == pin["size"]
            and hashlib.sha256(path.read_bytes()).hexdigest() == pin["sha256"])


if not matches(target):
    url = f'https://github.com/irnbru-pm/cf/releases/download/{pin["release"]}/{pin["artifact"]}'
    with tempfile.TemporaryDirectory(dir=target.parent) as directory:
        archive = Path(directory) / "cf.tgz"
        subprocess.run(["/usr/bin/curl", "--fail", "--location", "--silent", "--show-error",
                        "--proto", "=https", "--proto-redir", "=https", "--max-filesize", str(pin["size"]),
                        "--max-time", "600", "--output", archive, url], check=True)
        if not matches(archive):
            raise ValueError("Cloudflare CLI release does not match the reviewed pin.")
        archive.replace(target)
