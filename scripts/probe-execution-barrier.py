#!/usr/bin/env python3
"""Counterexample probes only; never enables installer mutations or touches /opt/av."""
import fcntl
import json
import os
from pathlib import Path
import platform
import subprocess
import tempfile

repo = Path(__file__).resolve().parent.parent
identity = os.environ.get("IRNBRU_SIGNING_IDENTITY", os.environ.get("AV5_SIGNING_IDENTITY", "Developer ID Application: Max Howell (ZU76A67LGU)"))
results = {"os": platform.mac_ver()[0], "kernel": platform.release(), "signing_identity": identity}
with tempfile.TemporaryDirectory(prefix="irnbru-exec-barrier-") as directory:
    def fixture(name):
        binary = Path(directory) / name
        subprocess.run(["xcrun", "clang", str(repo / "Tests/ExecutionBarrier/fixture.c"), "-o", str(binary)], check=True)
        subprocess.run(["codesign", "--force", "--sign", identity, "--options", "runtime", str(binary)], check=True, capture_output=True)
        assert subprocess.run([str(binary)], timeout=5).returncode == 0
        return binary
    binary = fixture("flock")
    with binary.open("rb") as file:
        fcntl.flock(file, fcntl.LOCK_EX | fcntl.LOCK_NB)
        results["exec_with_exclusive_flock"] = subprocess.run([str(binary)], timeout=5).returncode
    binary = fixture("write-fd")
    writer = os.open(binary, os.O_WRONLY | os.O_CLOEXEC)
    try:
        try:
            results["exec_with_write_fd"] = subprocess.run([str(binary)], timeout=5).returncode
        except OSError as error:
            results["exec_with_write_fd"] = {"errno": error.errno}
    finally:
        os.close(writer)
    binary = fixture("already-running")
    child = subprocess.Popen([str(binary), "wait"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    try:
        assert child.stdout.readline().strip() == "ready"
        try:
            writer = os.open(binary, os.O_WRONLY | os.O_CLOEXEC)
        except OSError as error:
            results["write_open_while_running"] = {"errno": error.errno}
        else:
            os.close(writer)
            results["write_open_while_running"] = "succeeded; no bytes written"
    finally:
        child.communicate("\n", timeout=5)
    # F_SETLEASE and F_WRLCK are from the installed macOS SDK. A failed lease
    # is not evidence of an execution barrier and cannot authorize an update.
    binary = fixture("lease")
    with binary.open("r+b") as file:
        try:
            fcntl.fcntl(file, 106, 3)
        except OSError as error:
            results["write_lease"] = {"errno": error.errno, "description": os.strerror(error.errno)}
        else:
            results["write_lease"] = "acquired; execution exclusion NOT established"
print(json.dumps(results, indent=2))
