"""Run the release XPC requirement against isolated Developer ID peers on macOS."""
from pathlib import Path
import os
import plistlib
import shutil
import subprocess
import tempfile

here = Path(__file__).resolve().parent
policy = (here.parents[1] / 'Sources/CProcessInfo/include/IrnBruHelperRequirement.h').read_text()
identity = 'Developer ID Application: Max Howell (ZU76A67LGU)'
fixture_id = 'dev.mxcl.irnbru.fixture.explicit-false'


def run(*args, **kwargs):
    return subprocess.run(args, check=True, **kwargs)


def sign(path, identifier, entitlements=None):
    options = ['--entitlements', entitlements] if entitlements else []
    run('codesign', '--force', '--sign', identity, '--options', 'runtime', '--timestamp=none',
        '--identifier', identifier, *options, path)


with tempfile.TemporaryDirectory() as directory:
    work = Path(directory)
    domain = f'gui/{os.getuid()}'
    clients = {}
    for case, team, category, identifier in [
        ('match', 'ZU76A67LGU', 6, fixture_id),
        ('wrong-team', 'FIXTURE000', 6, fixture_id),
        ('wrong-category', 'ZU76A67LGU', 3, fixture_id),
        ('wrong-id', 'ZU76A67LGU', 6, fixture_id + '.other'),
    ]:
        # Use isolated signing identifiers even for the debuggable negative fixture.
        header = policy.replace('dev.mxcl.irnbru.helper', identifier).replace('ZU76A67LGU', team)
        (work / 'IrnBruHelperRequirement.h').write_text(header.replace('"validation-category", 6', f'"validation-category", {category}'))
        client = work / case
        run('clang', '-fblocks', '-I', work, here / 'HelperRequirementFixture.c', '-o', client)
        sign(client, fixture_id + '.client')
        clients[case] = client

    for entitlement in ('false', 'absent', 'true'):
        server = work / ('server-' + entitlement)
        shutil.copy2(clients['match'], server)
        plist = None
        if entitlement != 'absent':
            plist = work / 'entitlements.plist'
            plist.write_bytes(plistlib.dumps({'com.apple.security.get-task-allow': entitlement == 'true'}))
        sign(server, fixture_id, plist)
        service = f'{fixture_id}.{work.name}.{entitlement}'
        job = work / 'service.plist'
        job.write_bytes(plistlib.dumps(dict(Label=service, ProgramArguments=[str(server), 'server', service],
                                            MachServices={service: True})))
        run('launchctl', 'bootstrap', domain, job)
        try:
            for name, client in clients.items():
                for denied in (None, 'com.apple.trustd.agent', service):
                    profile = '(version 1)(allow default)'
                    if denied:
                        profile += f'(deny mach-lookup (global-name "{denied}"))'
                    result = subprocess.run(['sandbox-exec', '-p', profile, client, 'client', service],
                                            capture_output=True, text=True, timeout=15)
                    expected = ('Connection invalid' if denied == service else
                                'fixture' if name == 'match' and entitlement == 'false' else 'Peer Forbidden')
                    assert (result.stdout.strip(), result.returncode) == (expected, int(expected != 'fixture')), (
                        name, entitlement, denied, result)
        finally:
            run('launchctl', 'bootout', domain + '/' + service)
