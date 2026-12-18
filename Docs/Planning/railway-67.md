# Railway host selection and denial in Tart

See the [process decision follow-up](vault-process-decisions.md) for updated approval behavior and Tart results.

[Issue 67](https://github.com/irnbru-pm/irnbru/issues/67) follows up on
[the socket-only test](vault-rc1.md#railway-permissions). The original
worker still loads configuration repeatedly. The [launcher fix](https://github.com/irnbru-pm/railway-cli/commit/1bf8ac490ee4b702a0e5eb9a6f6ced06aacdcd79)
stops forwarding credential operations after a failed reply on the current
worker socket. A new invocation starts independently. The helper's approval
policy and grant lifetime are unchanged.

## Results on macOS 27.2 (26B123)

The guest installer validated the pinned archive and activated the signed
bundle under /opt/bru. The Developer ID signed test helper ran the OAuth
service and real approval cards over XPC. A fixture policy required review
for all reads. The probe counted distinct pending requests with visible
cards and activated the enabled Deny button through AppKit.

| Command or input | 5.75.0-irnbru.4 | 5.75.0-irnbru.5 |
| --- | --- | --- |
| status, service restart, variables list, run env | Three visible denials per command | One each, then exit 1 |
| staging, dev, develop with status | Three visible denials each | No request, explicit RAILWAY_ENV error |
| Empty or unknown RAILWAY_ENV | Untested | Same early failure |
| Explicit production or unset with whoami | Production hostname | Production hostname |
| staging or dev with whoami | Production hostname | Launcher rejects the selection before spawning the worker |

The last row's revised behavior follows from the unconditional launcher
guard and the status checks. Separate staging runs of whoami with each
explicit token variable set to a synthetic value exited 1 with the host
error. Uppercase PRODUCTION passed the guard. RAILWAY_ENV selects the
API deployment, separate from a project's deployment environment.

The guest redirected backboard.railway.com and its staging and development
counterparts to loopback. A local TLS listener recorded the requested name
and rejected the handshake. No real account, successful remote authentication
or live API response was tested. With the forced review policy, whoami
still requested four separate **Allow Once** decisions in both builds.
The probe granted these synthetic reads individually through the helper.
Successful reads are never cached by this change.

## Reproduction

Build with `bash Tests/Integration/test-keychain.sh --build-revocation-probe`.
Copy the returned Helper.app, [LaunchAgent](../../Tests/Integration/railway-ui.plist),
[TLS listener](../../Tests/Integration/railway-sni.py) and the
[pinned archive](../../Isotopes/railway/release.json) as pkg.tgz to
/Users/admin/rev in a fresh disposable Apple Silicon Tart guest. Use an
empty Keychain and no existing /opt/bru. Run only inside this guest.

```sh
cd /Users/admin/rev
sudo ./Helper.app/Contents/MacOS/Probe --disposable-guest --install-railway
echo '127.0.0.1 backboard.railway.com backboard.railway-develop.com backboard.railway-staging.com' | sudo tee -a /etc/hosts
sudo /usr/bin/python3 railway-sni.py --disposable-guest
```

Once the listener prints ready, use a second guest shell as admin.

```sh
cd /Users/admin/rev
launchctl bootstrap "gui/$(id -u)" railway-ui.plist
tail -F output stderr
```

Require ALL PASSED, exit 0 and only backboard.railway.com at the listener.
The [probe](../../Tests/Integration/RailwayApprovalProbe.swift) restricts
outbound network access to local port 443. Its 30-second observation limit
applies only to the test. Discard the guest after the run.
