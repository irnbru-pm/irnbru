#!/usr/bin/env python3
"""Exercise the agent entry point, including resume after a tap branch moves."""
import json
import os
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
CHECK = ROOT / "Scripts/check-tap-dsl"
FORMULA = ROOT / "Native/bru/src/tap/terraform.rb"


def run(*args, cwd=None, env=None):
    return subprocess.check_output(args, cwd=cwd, env=env, text=True).strip()


with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    upstream = root / "tap"
    state = root / "state"
    run("git", "init", "-q", upstream)
    formula = upstream / "Formula/terraform.rb"
    formula.parent.mkdir()
    # The two interpreters will resolve different dependencies in this fixture.
    original = FORMULA.read_text()
    formula.write_text(original.replace('  conflicts_with', '  depends_on "wrong" if RUBY_VERSION.start_with?("2.")\n  conflicts_with'))
    run("git", "add", ".", cwd=upstream)
    def commit():
        run("git", "-c", "user.name=Test", "-c", "user.email=test@localhost",
            "-c", "commit.gpgsign=false", "commit", "-qam", "fixture", cwd=upstream)
    commit()
    pin = run("git", "rev-parse", "HEAD", cwd=upstream)
    env = dict(os.environ, GIT_CONFIG_COUNT="1", GIT_CONFIG_KEY_0=f"url.{upstream}.insteadOf",
               GIT_CONFIG_VALUE_0="https://github.com/hashicorp/homebrew-tap.git")
    cmd = [CHECK, "--state", state]
    # A bounded case replay creates an unfinished manifest, as after interruption.
    run(*cmd, "--case", "shipped/terraform", env=env)
    formula.write_text(original)
    commit()
    processes = [subprocess.Popen(cmd, stdout=subprocess.PIPE, env=env) for _ in range(2)]
    for process in processes:
        process.communicate(timeout=60)
        assert process.returncode == 1
    folder = state/(state/"active-terraform").read_text()
    manifest = json.loads((folder/"manifest.json").read_text())
    assert manifest["repos"]["tap"][1] == pin
    report = json.loads((folder/"report.json").read_text())
    assert report["cases"]["shipped/terraform"]["status"] == "match"
    diff = report["cases"]["tap/terraform"]["differences"]
    assert diff == {"dependencies": {"homebrew": [], "irnbru": ["wrong"]}}, diff
    before = (folder/"report.json").stat().st_mtime_ns
    assert subprocess.run([*cmd, "--replay", folder.name], env=env).returncode == 1
    assert (folder/"report.json").stat().st_mtime_ns == before
    print("Pinned resume, overlapping callers, field-level drift and completed replay passed.")
