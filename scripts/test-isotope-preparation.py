#!/usr/bin/env python3
"""Exercise clean-source preparation without changing real Isotope checkouts."""
from pathlib import Path
import shutil
import subprocess
import tempfile

script = Path(__file__).resolve().with_name("prepare-isotopes.sh")


def run(directory, *args, ok=True):
    result = subprocess.run(args, cwd=directory, capture_output=True, text=True)
    if ok:
        assert result.returncode == 0, result.stderr
    else:
        assert result.returncode != 0, result.stdout
    return result


def init(path):
    path.mkdir()
    run(path, "git", "init", "-q")
    run(path, "git", "config", "user.name", "Fixture")
    run(path, "git", "config", "user.email", "fixture@example.invalid")


with tempfile.TemporaryDirectory(prefix="irnbru-source-test-") as temporary:
    base = Path(temporary)
    source, app = base / "source", base / "app"
    init(source)
    (source / "payload").write_text("published\n")
    run(source, "git", "add", ".")
    run(source, "git", "commit", "-qm", "Fixture source")
    init(app)
    run(app, "git", "-c", "protocol.file.allow=always", "submodule", "add",
        str(source), "Isotopes/gh-cli")
    (app / "scripts").mkdir()
    shutil.copy(script, app / "scripts" / script.name)
    run(app, "git", "add", ".")
    run(app, "git", "commit", "-qm", "Pin fixture")
    run(app, "bash", "scripts/prepare-isotopes.sh")
    checkout = app / "Isotopes/gh-cli"
    (checkout / "payload").write_text("local edit\n")
    result = run(app, "bash", "scripts/prepare-isotopes.sh", ok=False)
    assert "local changes" in result.stderr
    assert (checkout / "payload").read_text() == "local edit\n"
    (checkout / "payload").write_text("published\n")
    (checkout / "extra.go").write_text("untracked source\n")
    result = run(app, "bash", "scripts/prepare-isotopes.sh", ok=False)
    assert "local changes" in result.stderr
    assert (checkout / "extra.go").read_text() == "untracked source\n"
    (checkout / "extra.go").unlink()
    run(app, "bash", "scripts/prepare-isotopes.sh")
print("Clean source accepted; tracked and untracked changes refused and preserved.")
