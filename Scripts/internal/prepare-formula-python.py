"""Install verified Python build tools inside the formula runtime's signature."""
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tarfile
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[2]
PINS = ROOT / "Native/bru/src/tap/python/tools.json"


def package(resources, identity):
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
            if name.endswith(".whl"):
                with zipfile.ZipFile(source) as wheel:
                    wheel.extractall(tools)
                continue
            with tarfile.open(fileobj=source) as archive:
                for member in archive:
                    rel = Path(member.name).relative_to("python")
                    if not member.isfile() or not (str(rel) == "bin/python3.13" or
                            (str(rel).startswith("lib/python3.13/") and rel.suffix == ".py"
                             and not {"test", "tests", "site-packages"}.intersection(rel.parts)) or
                            str(rel) == "lib/python3.13/LICENSE.txt" or str(rel).startswith("share/licenses/")):
                        continue
                    dest = prefix / rel
                    dest.parent.mkdir(parents=True, exist_ok=True)
                    with archive.extractfile(member) as src, dest.open("xb") as out:
                        shutil.copyfileobj(src, out)
    (prefix / "lib/python3.13/lib-dynload").mkdir(exist_ok=True)
    binary = prefix / "bin/python3.13"
    binary.chmod(0o755)
    subprocess.run(["/usr/bin/codesign", "--force", "--sign", identity, "--options", "runtime",
                    "--timestamp", binary], check=True)
    shutil.copyfile(ROOT / "Native/bru/src/tap/python/build.py", prefix / "build.py")
