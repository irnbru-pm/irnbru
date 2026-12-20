#!/usr/bin/env python3
"""Acquire the exact reviewed gh release; never build or re-sign its bytes."""
import hashlib
import json
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]


def command(*args):
    return subprocess.run(args, check=True, capture_output=True, text=True)


def read_pin(path):
    pin = json.loads(path.read_text())
    expected = dict(schema=1, package="gh", repository="irnbru-pm/gh-cli",
                    artifact="gh-darwin-arm64", identifier="dev.mxcl.irnbru.gh",
                    team="ZU76A67LGU", architecture="arm64", minimum_macos="27.0",
                    approval_service="dev.mxcl.irnbru.approval")
    if any(pin.get(k) != v for k, v in expected.items()):
        raise ValueError("Unexpected gh release identity or compatibility.")
    if (type(pin.get("revision")) is not int or pin["revision"] < 1
            or not re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+", pin.get("upstream_tag", ""))
            or pin.get("release") not in (f'{pin["upstream_tag"]}{suffix}{pin["revision"]}'
                                          for suffix in ("+bru.", "-irnbru."))):
        raise ValueError("Release version does not match upstream version and revision.")
    for key, length in [("sha256", 64), ("source_commit", 40), ("upstream_commit", 40)]:
        if not re.fullmatch("[0-9a-f]{" + str(length) + "}", pin.get(key, "")):
            raise ValueError("Invalid " + key)
    if type(pin.get("size")) is not int or not 0 < pin["size"] <= 128 * 1024 * 1024:
        raise ValueError("Invalid artifact size.")
    return pin


def matches(path, pin):
    if not path.is_file() or path.stat().st_size != pin["size"]:
        return False
    return hashlib.sha256(path.read_bytes()).hexdigest() == pin["sha256"]


def verify(path, pin):
    if not matches(path, pin):
        raise ValueError("gh does not match the checked-in size and SHA-256.")
    rule = ('anchor apple generic and certificate leaf[subject.OU] = "ZU76A67LGU" '
            'and certificate leaf[field.1.2.840.113635.100.6.1.13] exists '
            'and identifier "dev.mxcl.irnbru.gh"')
    command("/usr/bin/codesign", "--verify", "--strict", "--all-architectures", "-R", "=" + rule, str(path))
    info = command("/usr/bin/codesign", "-d", "--verbose=4", str(path)).stderr
    flags = re.search(r"flags=0x([0-9a-fA-F]+)", info)
    if not flags or not int(flags[1], 16) & 0x10000:
        raise ValueError("gh lacks Hardened Runtime.")
    entitlements = command("/usr/bin/codesign", "-d", "--entitlements", ":-", str(path)).stdout.strip()
    if entitlements and plistlib.loads(entitlements.encode()):
        raise ValueError("gh has unexpected entitlements.")
    if command("/usr/bin/lipo", "-archs", str(path)).stdout.strip() != "arm64":
        raise ValueError("Unexpected gh architecture.")


def prepare(root=ROOT):
    pin = read_pin(root / "Isotopes/gh/release.json")
    cache = root / "Build/catalog"
    cache.mkdir(parents=True, exist_ok=True)
    artifact = cache / "gh"
    if not matches(artifact, pin):
        url = f'https://github.com/{pin["repository"]}/releases/download/{pin["release"]}/{pin["artifact"]}'
        with tempfile.TemporaryDirectory(prefix="gh-download-", dir=cache) as temporary:
            candidate = Path(temporary) / "gh"
            command("/usr/bin/curl", "--fail", "--location", "--silent", "--show-error",
                    "--proto", "=https", "--proto-redir", "=https",
                    "--max-filesize", str(pin["size"]), "--connect-timeout", "30",
                    "--max-time", "600", "--output", str(candidate), url)
            verify(candidate, pin)
            candidate.chmod(0o755)
            candidate.replace(artifact)
    # Validate cached bytes too; neither cache presence nor a remote manifest is authority.
    verify(artifact, pin)
    artifact.chmod(0o755)
    generated = root / "Sources/IrnBruInstallation/GeneratedCatalog.swift"
    # Preserve the catalog identity of the original upstream-only gh pin.
    version = pin["release"] if "+bru." in pin["release"] else pin["upstream_tag"]
    content = (
        "// Generated from the reviewed Isotopes/gh/release.json pin.\n"
        "extension Catalog {\n"
        f'    public static let downloadURL = "https://github.com/{pin["repository"]}/releases/download/{pin["release"]}/{pin["artifact"]}"\n'
        f'    public static let current = Catalog(digest: "{pin["sha256"]}", '
        f'version: "{version}", size: {pin["size"]})\n'
        "}\n")
    if not generated.exists() or generated.read_text() != content:
        generated.write_text(content)
    print(f'Verified gh {pin["release"]}: {pin["sha256"]}')


if __name__ == "__main__":
    prepare()
