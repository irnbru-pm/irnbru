"""Reconcile the #56 comparison with the two pinned registries, without running either product."""

import csv
import json
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
VAULT = "1a3dd907c8ee393998f8fe0176fccab8253d52a1"


def registry(file, name):
    source = subprocess.check_output(
        ["git", "-C", sys.argv[1], "show", f"{VAULT}:src/isotopes/hardeners/{file}.rs"],
        text=True,
    )
    return source.split(f"const {name}:", 1)[1].split("\n];", 1)[0]


def check(actual, expected, label):
    if actual != expected:
        raise SystemExit(f"{label} differs\nObserved: {actual}\nExpected: {expected}")


named = registry("mod", "HARDENERS")
registrations = {name: kind for kind, name in re.findall(r'(\w+)_hardener!\(\w+, "(.*?)"', named)}
for name in re.findall(r'HardenerSpec \{\s+name: "([^"]+)"', named):
    registrations[name] = "gated"
wrappers = set(re.findall(r'(?:one|multi)\(\s*"([^"]+)"', registry("env_wrapper", "WRAPPERS")))
check(set(registrations) & wrappers, {"doctl", "hcloud"}, "Overlapping wrappers")
for name in wrappers:
    registrations.setdefault(name, "environment wrapper")

with (ROOT / "Docs/Planning/vault-inventory-rc1.csv").open() as stream:
    header, *rows = csv.reader(stream)
actual = {name: kind for name, kind, *_ in rows if kind not in ("signing gate", "IrnBru only")}
check(actual, registrations, "Vault integrations")
check({r[0] for r in rows if r[1] == "signing gate"}, {"ssh-agent", "gpg-signing"}, "Signing")
check(len(rows), len(registrations) + 2 + 5, "Total rows")
pins = {p.parent.name: json.loads(p.read_text())["release"] for p in (ROOT / "Isotopes").glob("*/release.json")}
aws = (ROOT / "Sources/IrnBruInstallation/GeneratedAWSCatalog.swift").read_text()
pins["aws"] = re.search(r'let version = "([^"]+)"', aws)[1]
check({r[2]: r[3] for r in rows if r[3] and r[3] != "bundled"}, pins, "IrnBru baselines")
for name, kind, counterpart, pin, disposition, scope in rows:
    if not scope or disposition not in {"covered", "intentionally different", "missing", "unresolved"}:
        raise SystemExit(f"Missing disposition for {name or counterpart}")
print(f"{len(rows)} rows checked, {len(registrations)} Vault registrations, {len(pins)} IrnBru baselines")
