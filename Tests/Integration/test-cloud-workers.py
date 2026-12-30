#!/usr/bin/env python3
"""Exercise packaged Phase 2 workers with an isolated home and a disposable broker."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import socket
import struct
import subprocess
import tarfile
import tempfile
import threading


def run(worker, args, home, allow, records=None):
    records = {} if records is None else records
    local, remote = socket.socketpair()
    requests = []
    errors = []

    def serve():
        try:
            with local, local.makefile('rb') as stream:
                while header := stream.read(4):
                    size, = struct.unpack('!I', header)
                    assert 0 < size <= 262144
                    request = json.loads(stream.read(size))
                    requests.append(request)
                    profile = request['profile']
                    op = request['op']
                    value = records.get(profile)
                    permitted = allow and (op == 'use' or request['expected'] == value)
                    if permitted and op == 'save':
                        records[profile] = request['value']
                    elif permitted and op == 'delete':
                        records.pop(profile, None)
                    body = json.dumps({'ok': permitted, 'value': value if permitted and op == 'use' else None}).encode()
                    local.sendall(struct.pack('!I', len(body)) + body)
        except Exception as error:
            errors.append(error)

    # dup the child socket onto fd 3 inside the subprocess, before starting the worker.
    shell = 'exec 3<&' + str(remote.fileno()) + '; exec "$@"'
    child = subprocess.Popen(['/bin/sh', '-c', shell, 'broker-test', *worker, *args],
                             env={'HOME': str(home), 'PATH': '/usr/bin:/bin', 'CI': '1', 'NO_UPDATE_NOTIFIER': '1',
                                  'HOG_NO_UPDATE_CHECK': '1', 'HOG_NO_TELEMETRY': '1'},
                             cwd=home, pass_fds=(remote.fileno(),), stdin=subprocess.DEVNULL,
                             stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    remote.close()
    thread = threading.Thread(target=serve, daemon=True)
    thread.start()
    try:
        output = child.communicate(timeout=30)[0]
    finally:
        if child.poll() is None:
            child.kill()
            child.wait()
        thread.join(5)
    assert not errors and not thread.is_alive(), errors
    return child.returncode, requests, output


def check(tool, archive):
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        with tarfile.open(archive) as data:
            for entry in data:
                path = Path(entry.name)
                if path.is_absolute() or '..' in path.parts or not (entry.isfile() or entry.isdir()):
                    raise ValueError('Unexpected artifact entry')
                data.extract(entry, root)
        contents = root / (tool.capitalize() + '.app/Contents')
        subprocess.run(['codesign', '--verify', '--deep', '--strict', contents.parent], check=True)
        home = root / 'home'
        home.mkdir()
        worker = [contents / 'Helpers/worker']
        if tool == 'hog':
            status, requests, output = run(worker, ['auth', 'login', '--help'], home, False)
            assert status == 0 and not requests and b'IrnBru' in output, output[-500:]
            folder = home / 'Library/Application Support/hog-irnbru'
            folder.mkdir(parents=True, exist_ok=True)
            host = 'https://us.posthog.com'
            record = dict(type='personal_api_key', host=host, projectId='42', store='keychain')
            settings = folder / 'settings.json'
            settings.write_text(json.dumps({'logins': {host: {'42': record}}}))
            (home / 'posthog.json').write_text(json.dumps({'host': host, 'projectId': '42'}))
            profile = 'us.posthog.com.42'
            token = 'phx_synthetic_posthog'
            records = {profile: json.dumps({'apiKey': token})}
            for allow in (False, True):
                status, requests, output = run(worker, ['auth', 'logout'], home, allow, records)
                assert (status == 0) == allow, (status, output[-500:])
                assert [r['op'] for r in requests] == (['use', 'delete'] if allow else ['use']), requests
                assert all(r['profile'] == profile for r in requests)
                assert (profile in records) != allow
                assert token.encode() not in output and token not in settings.read_text()
                assert not (folder / 'credentials.json').exists()
            print('hog: passed packaged credential checks', flush=True)
            return
        scripts = {'firebase': 'firebase/lib/bin/firebase.js', 'vercel': 'vercel/dist/index.js'}
        if tool in scripts:
            worker += ['--no-global-search-paths', '--', contents / 'Resources' / scripts[tool]]
        status, _, output = run(worker, ['login', '--help'], home, True)
        assert status == 0 and b'login' in output.lower(), (tool, 'login help', status, output[-800:])
        command = {'firebase': ['login:list'], 'vercel': ['whoami'], 'supabase': ['projects', 'list'],
                   'railway': ['whoami']}[tool]
        status, requests, output = run(worker, command, home, False)
        assert status != 0 and requests and all(r['op'] == 'use' for r in requests), (tool, 'denied use', status, output[-800:])
        if tool == 'vercel':
            auth = home / 'Library/Application Support/com.vercel.cli/auth.json'
            profile = 'cli-' + hashlib.sha256(str(auth).encode()).hexdigest()[:16]
            assert requests[0]['profile'] == profile, (requests[0]['profile'], profile)
            # Exercise the same public store used by upstream device login, refresh and logout.
            store = contents / 'Resources/vercel/node_modules/@vercel/cli-auth/credentials-store.js'
            script = """const store = require(process.argv[1]);
              const dir = process.argv[2];
              if (store.readCredentials(dir).refreshToken !== 'fixture-refresh') process.exit(1);
              store.writeCredentials(dir, {token: 'fixture-first'});
              if (store.readCredentials(dir).token !== 'fixture-first') process.exit(1);
              store.writeCredentials(dir, {token: 'fixture-refreshed'});"""
            records = {profile: json.dumps({'token': 'fixture', 'refreshToken': 'fixture-refresh', 'expiresAt': 1800000000,
                                            'userId': 'example', 'cachedUser': {'id': 'example'}})}
            status, requests, output = run([worker[0], '--no-global-search-paths', '-e', script, store, auth.parent], [], home, True, records)
            assert status == 0 and [r['op'] for r in requests] == ['use', 'save', 'use', 'save']
            script = """const store = require(process.argv[1]);
              const dir = process.argv[2];
              if (store.readCredentials(dir).token !== 'fixture-refreshed') process.exit(1);
              store.clearAllCredentialsStrict(dir);"""
            status, requests, _ = run([worker[0], '--no-global-search-paths', '-e', script, store, auth.parent], [], home, True, records)
            assert status == 0 and not records and [r['op'] for r in requests] == ['use', 'delete']
        if tool == 'railway':
            records = {'default': json.dumps({'accessToken': 'fixture-access', 'refreshToken': 'fixture-refresh'})}
            status, requests, output = run(worker, ['logout'], home, True, records)
            assert status == 0 and not records and any(r['op'] == 'delete' for r in requests)
            prefs = json.loads((home / '.railway-irnbru/config.json').read_text())
            assert not prefs['user']
        if tool == 'firebase':
            records = {'default': json.dumps({'user': {'email': 'test@example.invalid'},
                                              'tokens': {'refresh_token': 'fixture-refresh'},
                                              'additionalAccounts': [{'user': {'email': 'extra@example.invalid'},
                                                                      'tokens': {'refresh_token': 'fixture-other'}}]})}
            status, _, output = run(worker, ['login:list'], home, True, records)
            assert b'extra@example.invalid' in output and b'fixture-other' not in output
            assert status == 0 and b'test@example.invalid' in output and b'fixture-refresh' not in output
        if tool == 'supabase':
            # Permit the fixture write while keeping the upstream best-effort telemetry lookup offline.
            offline = ['/usr/bin/sandbox-exec', '-p', '(version 1)(allow default)(deny network-outbound (remote ip))', *worker]
            token = 'sbp_' + 'a' * 40
            records = {}
            status, requests, output = run(offline, ['login', '--token', token], home, True, records)
            assert status == 0 and any(r['op'] == 'save' for r in requests), (tool, 'save', status, output[-500:])
            assert json.loads(records['supabase']) == {'token': token}
            status, requests, output = run(offline, ['projects', 'list'], home, True, records)
            assert status != 0 and any(r['op'] == 'use' and r['profile'] == 'supabase' for r in requests)
            assert token.encode() not in output and not (home / '.supabase/access-token').exists()
        print(f'{tool}: passed packaged credential checks', flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('archives', type=Path, nargs='+', help='Tool archives built from pinned forks')
    for archive in parser.parse_args().archives:
        check(archive.name.removesuffix('-darwin-arm64.tar.gz').removesuffix('.tgz'), archive)
