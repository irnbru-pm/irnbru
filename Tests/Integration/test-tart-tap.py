#!/usr/bin/env python3
"""Compare the signed worker and Homebrew on real Tart tap release archives."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import zipfile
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
    names = ["softnet", "tart-guest-agent", "tart", "orchard", "tunnel-client"]
    subprocess.run([worker, output, *("tap.openai." + name for name in names)],
                   env=dict(os.environ, PATH="/usr/bin:/bin"), check=True)
    for name in names:
        rack = output/"pkg"/("tap.openai." + name)
        receipt, = rack.glob("*.json")
        identity = json.loads(json.loads(receipt.read_bytes())["identity"])
        keg = rack/identity["version"]
        release = work/identity["bottle_url"].rsplit("/", 1)[1]
        subprocess.run(["curl", "-fsSL", "--proto", "=https", "--proto-redir", "=https",
                        "--max-time", "300", "-o", release, identity["bottle_url"]], check=True)
        if hashlib.sha256(release.read_bytes()).hexdigest() != identity["bottle_digest"]:
            raise ValueError(f"{name}: release checksum differs from the receipt")

        reference = work/name
        stage = reference/"archive"
        stage.mkdir(parents=True)
        if zipfile.is_zipfile(release):
            with zipfile.ZipFile(release) as archive:
                for member in archive.infolist():
                    if Path(member.filename).name != member.filename or member.filename in (".", ".."):
                        raise ValueError(f"unexpected archive path: {member.filename!r}")
                    path = stage/member.filename
                    with archive.open(member) as src, path.open("xb") as dest:
                        shutil.copyfileobj(src, dest)
                    path.chmod(member.external_attr >> 16 & 0o777)
        else:
            with tarfile.open(release, "r:gz") as archive:
                for member in archive:
                    allowed = (name, "LICENSE", "README.md")
                    if name == "tart":
                        allowed = ("LICENSE", "tart.app/Contents/Info.plist", "tart.app/Contents/Resources/Assets.car",
                                   "tart.app/Contents/Resources/UPW Tart.icns", "tart.app/Contents/_CodeSignature/CodeResources",
                                   "tart.app/Contents/embedded.provisionprofile", "tart.app/Contents/MacOS/tart")
                    if not member.isfile() or member.name not in allowed:
                        raise ValueError(f"unexpected archive member: {member.name!r}")
                    path = stage/member.name
                    path.parent.mkdir(parents=True, exist_ok=True)
                    with path.open("xb") as out:
                        shutil.copyfileobj(archive.extractfile(member), out)
                    path.chmod(member.mode & 0o777)
        recipe = app/"Contents/Resources/OpenAIToolsTap"/(name + ".rb")
        request = dict(name=name, source=recipe.read_text(), owner="openai", work=str(reference),
                       members={}, real_completions=(name in ("tart", "orchard", "tunnel-client")), install=True, digest_files=True)
        model = json.loads(subprocess.check_output([brew, "ruby", ROOT/"Tools/TapDSL/reference.rb"],
            input=json.dumps(request), text=True, env={"HOME": str(Path.home()), "PATH": "/usr/bin:/bin",
            "HOMEBREW_DEVELOPER": "1", "HOMEBREW_NO_AUTO_UPDATE": "1", "HOMEBREW_NO_ANALYTICS": "1"}))
        assert (model["version"], model["url"], model["sha256"]) == (
            identity["version"], identity["bottle_url"], identity["bottle_digest"])
        actual = {str(path.relative_to(keg)): {"sha256": hashlib.sha256(path.read_bytes()).hexdigest(),
                  "executable": bool(path.stat().st_mode & 0o111)} for path in keg.rglob("*") if path.is_file()}
        if name in ("tart", "tunnel-client"):
            prefix = f"/opt/bru/opt/tap.openai.{name}"
            launcher = f"bin/{name}"
            wrapper = (reference/"keg"/launcher).read_text().replace(str(reference.resolve()/"keg"), prefix)
            assert (keg/launcher).read_text() == wrapper
            model["files"][launcher]["sha256"] = hashlib.sha256(wrapper.encode()).hexdigest()
        if name == "tart":
            subprocess.run(["codesign", "--verify", "--strict", "--deep", keg/"libexec/tart.app"], check=True)
        if request["real_completions"]:
            for rel in (f"etc/bash_completion.d/{name}", f"share/zsh/site-functions/_{name}",
                        f"share/fish/vendor_completions.d/{name}.fish"):
                expected = (reference/"keg"/rel).read_bytes()
                assert expected and expected == (keg/rel).read_bytes(), rel
        assert actual == model["files"], (actual, model["files"])
        if model.get("service_declared"):
            assert "The formula declares a background service. IrnBru installs the CLI only." in identity["preparation_notices"]
        if model.get("caveats"):
            assert all(line.strip() in identity["preparation_notices"] for line in model["caveats"].splitlines() if line.strip())
        print(f"{name} {model['version']}: file bytes, executable bits and release metadata match Homebrew.")

    env = dict(os.environ, IRNBRU_TUNNEL_OUTPUT=str(output), IRNBRU_ORCHARD_OUTPUT=str(output), IRNBRU_TART_OUTPUT=str(output), IRNBRU_TART_GUEST_OUTPUT=str(output), IRNBRU_SOFTNET_OUTPUT=str(output))
    subprocess.run(["swift", "test", "--scratch-path", "Build/swift-debug",
                    "--filter", "publishesPreparedTunnelClient|publishesPreparedOrchard|publishesTartWithSoftnet|publishesTartGuestAgent|publishesSoftnet|upgradesTartGuestAcrossTapPins"],
                   cwd=ROOT, env=env, check=True)
