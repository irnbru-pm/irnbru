#!/usr/bin/env python3
"""Compare the formula sandbox interpreter with Homebrew's arm64 macOS pin."""
import json
from pathlib import Path
import re
import subprocess

root = Path(__file__).resolve().parents[2]
pin = json.loads((root / "Native/bru/src/tap/ruby-pin.json").read_bytes())
revision = subprocess.check_output(
    ["git", "ls-remote", "https://github.com/Homebrew/brew.git", "HEAD"], text=True
).split()[0]
if not re.fullmatch("[0-9a-f]{40}", revision):
    raise SystemExit("Invalid Homebrew revision")


def vendor(name):
    url = f"https://raw.githubusercontent.com/Homebrew/brew/{revision}/Library/Homebrew/vendor/portable-ruby-{name}"
    return subprocess.check_output(
        ["curl", "-q", "-fsS", "--retry", "2", "--max-time", "30", url], text=True
    ).strip()


# Never source shell assignments from upstream.
version = vendor("version")
platform = dict(line.split("=", 1) for line in vendor("arm64-darwin").splitlines() if "=" in line)
expected = (pin["version"], "arm64_big_sur", pin["sha256"])
actual = (version, platform.get("ruby_TAG"), platform.get("ruby_SHA"))
if actual != expected:
    raise SystemExit(f"Portable Ruby drift at Homebrew/brew {revision}. Reviewed {expected!r}, upstream {actual!r}")
print(f"Portable Ruby {version} matches Homebrew/brew {revision} (arm64 macOS tag and SHA-256).")
