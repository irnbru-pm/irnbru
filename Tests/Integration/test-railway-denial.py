"""Run inside a disposable macOS guest with Railway.app in the working directory.
Deny every session request and count repeats without using the real broker.
"""
import json
import os
from pathlib import Path
import socket
import struct
import subprocess
import sys
import tempfile


def check_denial(worker, args):
    parent, child = socket.socketpair()
    parent.settimeout(10)

    def connect_worker():
        os.dup2(child.fileno(), 3, inheritable=True)

    with parent, child, tempfile.TemporaryDirectory() as home:
        env = {"HOME": home, "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8", "CI": "true"}
        with subprocess.Popen([worker, *args], cwd=home, env=env, pass_fds=(3, child.fileno()),
                              preexec_fn=connect_worker, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as proc:
            child.close()
            try:
                count = 0
                while True:
                    header = parent.recv(4, socket.MSG_WAITALL)
                    if not header:
                        break
                    size, = struct.unpack(">I", header)
                    assert 0 < size <= 262144 and count < 8
                    request = json.loads(parent.recv(size, socket.MSG_WAITALL))
                    assert request == dict(profile="default", op="use", expected=None, value=None)
                    response = b'{"ok":false,"error":"fixture"}'
                    parent.sendall(struct.pack(">I", len(response)) + response)
                    count += 1
                _, error = proc.communicate(timeout=10)
                assert count and proc.returncode != 0 and b"IrnBru denied credential operation" in error
                print("Denied", " ".join(args), "after", count, "requests")
            finally:
                if proc.poll() is None:
                    proc.kill()


if __name__ == "__main__":
    if sys.argv[1:] != ["--disposable-guest"]:
        raise SystemExit("Requires --disposable-guest")
    worker = Path("Railway.app/Contents/Helpers/worker").resolve(strict=True)
    for command in [["status"], ["service", "restart"], ["variables", "list"], ["run", "env"]]:
        check_denial(worker, command)
