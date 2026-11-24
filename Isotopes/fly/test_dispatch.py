"""Exercise the packaged upstream dispatcher with a synthetic credential broker."""
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import socket
import struct
import subprocess
import sys
import tempfile
import threading

worker = Path(sys.argv[1]).resolve()


def check(args, responses, success, output, env=None):
    with tempfile.TemporaryDirectory() as directory, tempfile.TemporaryFile() as log:
        Path(directory, "config.yml").write_text("last_login: " + datetime.now(timezone.utc).isoformat() + "\n")
        parent, child = socket.socketpair()
        with parent, child:
            parent.settimeout(20)
            # Preserve descriptor 3 across exec just as the signed launcher does.
            script = 'import os,sys; os.dup2(int(sys.argv[1]),3,inheritable=True); os.execv(sys.argv[2],sys.argv[2:])'
            environment = dict(HOME=directory, PATH='/usr/bin:/bin', FLY_CONFIG_DIR=directory, FLY_SEND_METRICS='false')
            with subprocess.Popen([sys.executable, '-c', script, str(child.fileno()), worker, *args],
                                  cwd=directory, env=dict(environment, **(env or {})), pass_fds=(child.fileno(),),
                                  stdin=subprocess.DEVNULL, stdout=log, stderr=log) as process:
                child.close()
                try:
                    with parent.makefile('rb') as stream:
                        for operation, response in responses:
                            size, = struct.unpack('!I', stream.read(4))
                            request = json.loads(stream.read(size))
                            assert request['op'] == operation, request['op']
                            frame = json.dumps(response).encode()
                            parent.sendall(struct.pack('!I', len(frame)) + frame)
                        assert not stream.read(1), 'unexpected credential request'
                    process.wait(timeout=20)
                finally:
                    process.kill()
            log.seek(0)
            text = log.read().decode()
            assert (process.returncode == 0) == success and output in text, (args, text)
            for path in Path(directory).rglob('*'):
                if path.is_file():
                    assert b'fo1_fixture' not in path.read_bytes(), path


denied = dict(ok=False, error='fixture denial')
missing = dict(ok=True, value=None)
check(['deploy', '--help'], [], True, 'deploy')
check(['version'], [], True, '0.5.16')
check(['apps', 'list'], [('use', denied)], False, 'fixture denial')
check(['status', '--app', 'example'], [('use', denied)], False, 'fixture denial')
check(['auth', 'logout'], [('use', missing), ('delete', missing)], True, 'no local access token')
check(['auth', 'forget', '-a', 'example'], [('delete', denied)], False, 'fixture denial')
class FlyFixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_POST(self):
        self.rfile.read(int(self.headers['Content-Length']))
        self.server.received.append(self.headers.get('Authorization'))
        data = json.dumps({'data': {'viewer': {'id': 'fixture', 'email': 'fixture@example.com'},
                                    'appcompact': {'id': 'example', 'name': 'example', 'hostname': 'example.fly.dev',
                                                   'organization': {'slug': 'test-org'}}}}).encode()
        self.send_response(200)
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b'[]')


with ThreadingHTTPServer(('127.0.0.1', 0), FlyFixture) as api:
    api.received = []
    thread = threading.Thread(target=api.serve_forever, daemon=True)
    thread.start()
    url = f'http://127.0.0.1:{api.server_port}'
    env = dict(FLY_API_BASE_URL=url, FLY_FLAPS_BASE_URL=url)
    try:
        session = dict(ok=True, value='fo1_fixture')
        check(['status', '-a', 'example'], [('use', session)], True, 'example.fly.dev', env)
        assert 'Bearer fo1_fixture' in api.received
        api.received.clear()
        check(['auth', 'whoami', '--json'], [], True, 'fixture@example.com', dict(env, FLY_API_TOKEN='fo1_external'))
        assert 'Bearer fo1_external' in api.received
    finally:
        api.shutdown()
        thread.join()
print('Packaged flyctl checks passed')
