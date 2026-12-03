#!/usr/bin/env python3
"""Compare the signed worker and Homebrew on real Tart tap release archives."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tarfile
import tempfile

ROOT = Path(__file__).resolve().parents[2]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("app", type=Path, help="signed IrnBru.app from Scripts/build.sh")
args = parser.parse_args()
app = args.app.resolve()
brew = shutil.which("brew") or "/opt/homebrew/bin/brew"
worker = app/"Contents/Library/PrivilegedHelperTools/bru-prepare"
subprocess.run(["codesign", "--verify", "--strict", "--deep", app], check=True)

with tempfile.TemporaryDirectory() as temp:
    work = Path(temp)
    output = work/"prepared"
    names = ["softnet", "tart-guest-agent"]
    subprocess.run([worker, output, *("tap.openai." + name for name in names)],
                   env=dict(os.environ, PATH="/usr/bin:/bin"), check=True)
    for name in names:
        rack = output/"pkg"/("tap.openai." + name)
        receipt, = rack.glob("*.json")
        identity = json.loads(json.loads(receipt.read_bytes())["identity"])
        keg = rack/identity["version"]
        release = work/(name + ".tar.gz")
        subprocess.run(["curl", "-fsSL", "--proto", "=https", "--proto-redir", "=https",
                        "--max-time", "300", "-o", release, identity["bottle_url"]], check=True)
        if hashlib.sha256(release.read_bytes()).hexdigest() != identity["bottle_digest"]:
            raise ValueError(f"{name}: release checksum differs from the receipt")

        reference = work/name
        stage = reference/"archive"
        stage.mkdir(parents=True)
        with tarfile.open(release, "r:gz") as archive:
            for member in archive:
                if not member.isfile() or member.name not in (name, "LICENSE", "README.md"):
                    raise ValueError(f"unexpected archive member: {member.name!r}")
                path = stage/member.name
                with path.open("xb") as out:
                    shutil.copyfileobj(archive.extractfile(member), out)
                path.chmod(member.mode & 0o777)
        recipe = app/"Contents/Resources/OpenAIToolsTap"/(name + ".rb")
        request = dict(name=name, source=recipe.read_text(), owner="openai", work=str(reference),
                       members={}, install=True, digest_files=True)
        model = json.loads(subprocess.check_output([brew, "ruby", ROOT/"Tools/TapDSL/reference.rb"],
            input=json.dumps(request), text=True, env={"HOME": str(Path.home()), "PATH": "/usr/bin:/bin",
            "HOMEBREW_DEVELOPER": "1", "HOMEBREW_NO_AUTO_UPDATE": "1", "HOMEBREW_NO_ANALYTICS": "1"}))
        assert (model["version"], model["url"], model["sha256"]) == (
            identity["version"], identity["bottle_url"], identity["bottle_digest"])
        actual = {str(path.relative_to(keg)): {"sha256": hashlib.sha256(path.read_bytes()).hexdigest(),
                  "executable": bool(path.stat().st_mode & 0o111)} for path in keg.rglob("*") if path.is_file()}
        assert actual == model["files"], (actual, model["files"])
        if model.get("caveats"):
            assert model["caveats"].strip() in identity["preparation_notices"]
        print(f"{name} {model['version']}: file bytes, executable bits and release metadata match Homebrew.")

    env = dict(os.environ, IRNBRU_TART_GUEST_OUTPUT=str(output), IRNBRU_SOFTNET_OUTPUT=str(output))
    subprocess.run(["swift", "test", "--scratch-path", "Build/swift-debug",
                    "--filter", "publishesTartGuestAgent|publishesSoftnet|upgradesTartGuestAcrossTapPins"],
                   cwd=ROOT, env=env, check=True)
