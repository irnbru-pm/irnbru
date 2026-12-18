"""Disposable Tart guest only. Record only TLS hostnames and reject each handshake."""
import os
import socket
import ssl
import subprocess
import sys

if (sys.argv[1:] != ["--disposable-guest"] or os.geteuid() != 0
        or not subprocess.check_output(["sysctl", "-n", "hw.model"]).startswith(b"VirtualMac")):
    raise SystemExit("Use sudo in a disposable Mac guest with --disposable-guest")


def reject_handshake(connection, name, context):
    print("requested", name, flush=True)
    return ssl.ALERT_DESCRIPTION_ACCESS_DENIED


context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
context.set_servername_callback(reject_handshake)
with socket.create_server(("127.0.0.1", 443)) as server:
    print("ready", flush=True)
    while True:
        client, _ = server.accept()
        with client:
            client.settimeout(5)
            try:
                context.wrap_socket(client, server_side=True)
            except OSError:
                pass
