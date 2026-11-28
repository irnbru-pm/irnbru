#!/usr/bin/env python3
"""Signed fixtures in a disposable user-owned prefix; no changes to /opt/av."""
import os
from pathlib import Path
import subprocess
import tempfile
repo = Path(__file__).resolve().parent.parent
identity = os.environ.get("IRNBRU_SIGNING_IDENTITY", os.environ.get("AV5_SIGNING_IDENTITY", "Developer ID Application: Max Howell (ZU76A67LGU)"))
with tempfile.TemporaryDirectory(prefix="irnbru-generation-fixtures-") as directory:
    for name in ["old", "new"]:
        path = str(Path(directory) / name)
        subprocess.run(["xcrun", "clang", '-DVERSION="' + name + '"', str(repo / "Tests/ExecutionBarrier/generation.c"), "-o", path], check=True)
        subprocess.run(["codesign", "--force", "--sign", identity, "--options", "runtime", "--identifier", "dev.mxcl.irnbru.gh", path], check=True)
    subprocess.run(["swift", "test", "--scratch-path", "Build/swift-debug", "--filter", "signedRunningGenerationSurvivesRacingActivation"], cwd=repo,
                   env=dict(os.environ, IRNBRU_UPDATE_FIXTURES=directory), check=True, timeout=180)
