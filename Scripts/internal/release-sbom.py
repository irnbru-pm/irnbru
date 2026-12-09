#!/usr/bin/env python3
"""Describe the release bundle and the dependency inputs linked into it."""

import argparse
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import plistlib
import re
import subprocess


ROOT = Path(__file__).resolve().parents[2]
NOASSERTION = "NOASSERTION"


def checksums(path):
    digests = (hashlib.sha1(), hashlib.sha256())
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            for digest in digests:
                digest.update(chunk)
    return [{"algorithm": digest.name.upper(), "checksumValue": digest.hexdigest()} for digest in digests]


def bundle_files(app):
    return [
        {"SPDXID": f"SPDXRef-File-{index}", "fileName": f"./{app.name}/{path.relative_to(app).as_posix()}",
         "checksums": checksums(path),
         "licenseConcluded": NOASSERTION, "copyrightText": NOASSERTION}
        for index, path in enumerate(sorted(app.rglob("*")))
        if not path.is_symlink() and path.is_file()
    ]


def dependencies():
    rust = subprocess.check_output([
        "cargo", "tree", "--locked", "--target", "aarch64-apple-darwin", "--edges", "normal,no-proc-macro",
        "--prefix", "none", "--format", "{p}", "-p", "bru", "-p", "irnbru-ssh-key", "-p", "irnbru-gpg-key",
    ], cwd=ROOT, text=True)
    for entry in sorted(set(filter(None, rust.splitlines()))):
        match = re.fullmatch(r"([\w-]+) v(\S+)(?: \((?!\*\)).+\))?(?: \(\*\))?", entry)
        if match is None:
            raise ValueError(f"Unexpected Cargo dependency: {entry}")
        name, version = match.groups()
        yield name, version, NOASSERTION

    for pin in json.loads((ROOT / "Package.resolved").read_text())["pins"]:
        yield pin["identity"], pin["state"].get("version") or pin["state"]["revision"], pin["location"]

    tap = ROOT / "Native/bru/src/tap"
    ruby = json.loads((tap / "ruby-pin.json").read_text())
    yield "Homebrew portable Ruby", ruby["version"], "https://github.com/Homebrew/homebrew-portable-ruby"
    yield "Homebrew formula library", (tap / "brew-revision.txt").read_text().strip(), "https://github.com/Homebrew/brew"

    for wheel, pin in json.loads((tap / "python/tools.json").read_text()).items():
        name, version, _ = wheel.split("-", 2)
        yield name, version, pin["url"]


def document(app, version, files):
    versions = sorted(set(dependencies()))
    components = json.loads((app / "Contents/Resources/component-versions.json").read_text())
    code = "".join(sorted(file["checksums"][0]["checksumValue"] for file in files)).encode()
    verification = hashlib.sha1(code).hexdigest()
    name = f"IrnBru-{version}"
    return {
        "spdxVersion": "SPDX-2.3", "dataLicense": "CC0-1.0", "SPDXID": "SPDXRef-DOCUMENT",
        "name": name, "documentNamespace": f"https://github.com/irnbru-pm/irnbru/spdx/{name}/{verification}",
        "creationInfo": {
            "creators": ["Tool: IrnBru release-sbom.py"],
            "created": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        },
        "packages": [
            {"SPDXID": "SPDXRef-App", "name": app.stem, "versionInfo": version, "downloadLocation": NOASSERTION,
             "filesAnalyzed": True, "packageVerificationCode": {"packageVerificationCodeValue": verification},
             "licenseConcluded": NOASSERTION, "licenseDeclared": "Apache-2.0", "copyrightText": NOASSERTION},
            *[
                {"SPDXID": f"SPDXRef-Component-{index}", "name": component, "versionInfo": str(version),
                 "downloadLocation": NOASSERTION, "filesAnalyzed": False, "licenseConcluded": NOASSERTION,
                 "licenseDeclared": NOASSERTION, "copyrightText": NOASSERTION}
                for index, (component, version) in enumerate(sorted(components.items()))
            ],
            *[
                {"SPDXID": f"SPDXRef-Dependency-{index}", "name": name, "versionInfo": resolved,
                 "downloadLocation": location, "filesAnalyzed": False, "licenseConcluded": NOASSERTION,
                 "licenseDeclared": NOASSERTION, "copyrightText": NOASSERTION}
                for index, (name, resolved, location) in enumerate(versions)
            ],
        ],
        "files": files,
        "relationships": [
            {"spdxElementId": "SPDXRef-DOCUMENT", "relationshipType": "DESCRIBES", "relatedSpdxElement": "SPDXRef-App"},
            *[
                {"spdxElementId": "SPDXRef-App", "relationshipType": "CONTAINS", "relatedSpdxElement": file["SPDXID"]}
                for file in files
            ],
            *[
                {"spdxElementId": "SPDXRef-App", "relationshipType": "CONTAINS", "relatedSpdxElement": f"SPDXRef-Component-{index}"}
                for index in range(len(components))
            ],
            *[
                {"spdxElementId": "SPDXRef-App", "relationshipType": "DEPENDS_ON", "relatedSpdxElement": f"SPDXRef-Dependency-{index}"}
                for index in range(len(versions))
            ],
        ],
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("app", type=Path)
    parser.add_argument("version")
    parser.add_argument("--verify", type=Path)
    args = parser.parse_args()
    info = plistlib.loads((args.app / "Contents/Info.plist").read_bytes())
    if info["CFBundleShortVersionString"] != args.version:
        parser.error("app version differs from release")
    files = bundle_files(args.app)
    if args.verify:
        sbom = json.loads(args.verify.read_bytes())
        if sbom["name"] != f"IrnBru-{args.version}" or sbom["files"] != files:
            parser.error("release SBOM does not match the app bundle")
    else:
        print(json.dumps(document(args.app, args.version, files), indent=2))
