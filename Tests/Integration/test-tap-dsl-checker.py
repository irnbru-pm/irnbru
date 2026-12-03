#!/usr/bin/env python3
"""Exercise the agent entry point, including resume after a tap branch moves."""
import json
import os
import runpy
import shutil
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

    # Move both companion files after pinning. A replay must evaluate the
    # original helper and JSON, even if the current branch would fail to load.
    checker = runpy.run_path(str(CHECK))
    shipped = ROOT/"Native/bru/src/tap/aws"
    shutil.copytree(shipped, upstream, dirs_exist_ok=True)
    config = upstream/"bottle-configs/ec2-instance-selector.json"
    helper = upstream/"ConfigProvider/config_provider.rb"
    data = json.loads(config.read_text())
    data["version"] = "7.8.9"
    config.write_text(json.dumps(data))
    helper.write_text(helper.read_text().replace("@config_data['version']",
                      "@config_data['version'] + (RUBY_VERSION.start_with?('2.') ? '.1' : '.2')"))
    run("git", "add", ".", cwd=upstream)
    commit()
    revision = run("git", "rev-parse", "HEAD", cwd=upstream)
    helper.write_text("raise 'wrong revision'")
    config.write_text("{}")
    commit()
    case = "aws/tap/ec2-instance-selector"
    source, inputs = checker["case_sources"](case, ["aws", "Formula/ec2-instance-selector.rb"],
                                            {"aws": [str(upstream), revision]})
    result = checker["compare"](case, source, shutil.which("brew") or "/opt/homebrew/bin/brew", inputs)
    assert result["differences"] == {"version": {"homebrew": "7.8.9.2", "irnbru": "7.8.9.1"}}, result
    print("Selector replay evaluated the pinned helper and JSON in both interpreters.")
