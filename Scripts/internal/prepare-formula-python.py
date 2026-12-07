"""Install verified Python build tools inside the formula runtime's signature."""
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[2]
PINS = ROOT / "Native/bru/src/tap/python/tools.json"


def package(resources):
    cache = ROOT / "Build/formula-python-cache"
    cache.mkdir(parents=True, exist_ok=True)
    prefix = resources / "python"
    tools = prefix / "tools"
    tools.mkdir(parents=True)
    for name, pin in json.loads(PINS.read_bytes()).items():
        path = cache / name
        if not path.exists():
            with tempfile.NamedTemporaryFile(dir=cache) as tmp:
                subprocess.run(["/usr/bin/curl", "-q", "-fsSL", "--proto", "=https", "--proto-redir", "=https",
                                "--max-time", "180", "-o", tmp.name, pin["url"]], check=True)
                shutil.copyfile(tmp.name, path)
        with path.open("rb") as source:
            digest = hashlib.sha256()
            for chunk in iter(lambda: source.read(1024 * 1024), b""):
                digest.update(chunk)
            if digest.hexdigest() != pin["sha256"]:
                raise ValueError(f"invalid Python tool digest: {name}")
            source.seek(0)
            with zipfile.ZipFile(source) as wheel:
                wheel.extractall(tools)
    shutil.copyfile(ROOT / "Native/bru/src/tap/python/build.py", prefix / "build.py")
