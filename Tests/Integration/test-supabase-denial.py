"""Run inside a disposable macOS guest with Supabase.app in the working directory.
Run with outbound networking disabled. The socket fixture never provides a token.
"""
import json
import os
from pathlib import Path
import socket
import struct
import subprocess
import sys
import tempfile


def check_denial(worker, args, profile):
    parent, child = socket.socketpair()
    parent.settimeout(10)

    def connect_worker():
        os.dup2(child.fileno(), 3, inheritable=True)

    with parent, child, tempfile.TemporaryDirectory() as home:
        for name, host in [("work", "api.supabase.com"), ("other", "example.invalid")]:
            Path(home, name + ".yaml").write_text(f"name: {name}\napi_url: https://{host}\nproject_host: supabase.co\ndashboard_url: https://supabase.com/dashboard\n")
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
                    assert profile and request == {"op": "use", "profile": profile}
                    response = b'{"ok":false,"error":"fixture"}'
                    parent.sendall(struct.pack(">I", len(response)) + response)
                    count += 1
                _, error = proc.communicate(timeout=10)
                assert proc.returncode != 0
                if profile is None:
                    assert count == 0 and b"Unsupported IrnBru credential endpoint" in error
                else:
                    assert count == 1 and b"IrnBru denied the credential operation" in error
                print("Rejected", " ".join(args), "with broker request count", count)
            finally:
                if proc.poll() is None:
                    proc.kill()


if __name__ == "__main__":
    if sys.argv[1:] != ["--disposable-guest"]:
        raise SystemExit("Requires --disposable-guest")
    worker = Path("Supabase.app/Contents/Helpers/worker").resolve(strict=True)
    check_denial(worker, ["projects", "list"], "supabase")
    check_denial(worker, ["projects", "list", "--profile", "work.yaml"], "work")
    check_denial(worker, ["projects", "list", "--profile", "other.yaml"], None)
    check_denial(worker, ["functions", "list", "--project-ref", "abcdefghijklmnopqrst"], "supabase")
    check_denial(worker, ["projects", "api-keys", "--project-ref", "abcdefghijklmnopqrst"], "supabase")
