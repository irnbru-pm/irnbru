#!/usr/bin/env python3
"""Compare release inputs before dispatch and again before publishing a draft."""

import argparse
import json
from pathlib import Path
import subprocess
import sys

CATALOG = "Scripts/internal/component-versions.json"
SWIFT = ("Package.swift", "Package.resolved", "Sources/CProcessInfo/")
RUST = (".cargo/", "Cargo.toml", "Cargo.lock")
BRIDGE = ("Native/link-swift.rs", "Native/bru-types/")
NATIVE = ("Native/bru/src/", "Native/bru/build.rs", "Native/bru/Cargo.toml", "Native/bru/preparation/", "Native/zb_core/", "Native/zb_io/")
AUTHORIZATION = ("Sources/IrnBruAuthorization/",)
INSTALLATION = ("Sources/IrnBruInstallation/",)
CORE = ("Sources/IrnBruCore/",)
AWS_BUILD = ("Scripts/internal/prepare-aws-launcher.sh", "Sources/IrnBruAWS/")
RUBY = ("Native/bru/src/tap/ruby-pin.json", "Native/bru/src/tap/ruby-requirement.txt",
        "Native/bru/src/tap/brew-revision.txt", "Native/bru/src/tap/python/tools.json",
        "Native/bru/src/tap/python/build.py", "Scripts/internal/prepare-formula-ruby.py",
        "Scripts/internal/prepare-formula-python.py")
SHARED_BUILD = ("Scripts/build-app.sh", ".github/workflows/release.yml",
                "Scripts/internal/signed-code-identity.sh")
COMPONENTS = {
    "IrnBruAWS": SWIFT + AUTHORIZATION + AWS_BUILD,
    "IrnBruGPG": SWIFT + AUTHORIZATION + ("Sources/IrnBruGPG/",),
    "IrnBruGPGKey": RUST + ("Native/GPGKey/",),
    "IrnBruHelper": SWIFT + AUTHORIZATION + INSTALLATION + CORE + AWS_BUILD + (
        "Sources/IrnBruHelper/", "Sources/IrnBruUI/", "Sources/IrnBruScriptRunner/",
        "Isotopes/", "Resources/", "Scripts/prepare-menu-icon.swift", "Scripts/prepare-app-icon.swift",
        "Scripts/internal/prepare-helper-signing.py",
    ),
    "IrnBruInstaller": SWIFT + INSTALLATION + CORE + AWS_BUILD + AUTHORIZATION + (
        "Sources/IrnBruInstaller/", "Isotopes/", "Scripts/internal/installer-unchanged.py",
    ),
    "IrnBruSSHKey": RUST + ("Native/SSHKey/",),
    "bru": ("VERSION", "Native/bru-cli/", "Sources/IrnBruScriptRunner/") + RUST + BRIDGE + SWIFT + AUTHORIZATION,
    "bru-prepare": RUST + NATIVE + BRIDGE + SWIFT + CORE + ("Sources/IrnBruPackageBridge/",),
    "FormulaRuby": RUBY,
}


def git(*args):
    return subprocess.check_output(["git", *args])


def catalog(commit):
    versions = json.loads(git("show", f"{commit}:{CATALOG}"))
    if not isinstance(versions, dict) or any(type(value) is not int or not 0 < value <= 2**31 - 1
                                              for value in versions.values()):
        raise ValueError(f"Invalid component versions at {commit}")
    return versions


def changed_inputs(base, candidate):
    return [path.decode() for path in git("diff", "--no-renames", "--name-only", "-z", base, candidate).split(b"\0") if path]


def matches(path, inputs):
    return any(path.startswith(item) if item.endswith("/") else path == item for item in inputs)


def check(base, candidate, review=None, version=None):
    current = catalog(candidate)
    if current.keys() != COMPONENTS.keys():
        raise ValueError("Component version catalog does not match the tracked build inputs")
    previous = catalog(base) if base else {}
    paths = changed_inputs(base, candidate) if base else []
    # Reviewed data ships independently of both native executables.
    paths = [p for p in paths if p not in {
        "Native/bru/preparation/core-post-install/vendors.json",
        "Isotopes/aws/manifest.json",
        "Native/bru/preparation/core-post-install/pins.json",
        "Native/bru/preparation/core-post-install/pins.cms",
        "Native/bru/preparation/core-post-install/legacy-ca-certificates.json",
        "Native/bru/preparation/core-post-install/legacy-fontconfig.json",
    }]
    requested = set()
    if review is not None:
        if not isinstance(review["bump"], list) or not set(review["bump"]) <= COMPONENTS.keys():
            raise ValueError("Invalid component list in release review")
        requested = set(review["bump"])
        if version != Path("VERSION").read_text().strip():
            paths.append("VERSION")
    errors = []
    for component, inputs in COMPONENTS.items():
        old = previous.get(component, 0)
        changed = next((path for path in paths if matches(path, inputs + SHARED_BUILD)), None)
        if current[component] < old:
            errors.append(f"{component}: version decreased from {old} to {current[component]}")
        elif current[component] == old and (changed or component in requested):
            if review is not None:
                if old >= 2**31 - 1:
                    raise ValueError(f"{component}: internal version exhausted")
                current[component] += 1
                continue
            errors.append(f"{component}: increase internal version above {old} ({changed} changed)")
    if review is not None and not errors and current != catalog(candidate):
        Path(CATALOG).write_text(json.dumps(current, indent=2) + "\n")
    return errors


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("candidate")
    parser.add_argument("--previous", default="")
    parser.add_argument("--apply-review", nargs=2, metavar=("JSON", "VERSION"))
    args = parser.parse_args()
    review, version = args.apply_review or (None, None)
    errors = check(args.previous, args.candidate, json.loads(Path(review).read_text()) if review else None, version)
    for error in errors:
        print(error, file=sys.stderr)
    sys.exit(bool(errors))
