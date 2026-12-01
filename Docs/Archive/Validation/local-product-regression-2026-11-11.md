# Local product regression — November 11, 2026

Completed on this development Mac running macOS 27. The signed app is installed
at `/Applications/IrnBru.app`. This is a local regression pass, not a declaration
that every release/distribution or real-account scenario has been verified.

## Automated and signed boundary checks

- Full Swift suite: 60 installation, 1 helper, 8 core and 47 authorization tests
  passed (116 total). Rust bru library: 48 tests passed.
- Signed management IPC: unsigned, wrong-role and debugger-enabled clients
  rejected; correct role accepted; unsupported protocol version rejected.
- Package IPC: unsigned/wrong-role clients, stale candidates and attempts to
  access management methods rejected.
- gh IPC: unsigned, wrong-role and signed-but-unmanaged clients rejected.
- Privileged installer: wrong roles/debug entitlement, invalid gh/AWS artifacts,
  stale AWS state, removal and obsolete jq mutation endpoints rejected.
- Data Protection Keychain: disposable value round-trip succeeded; all seven
  tested unentitled roles were rejected. The test value was deleted and absence
  verified. No existing credential was read by this probe.
- Shipped preparation sandbox: job writes/signing and DNS/HTTPS worked; unrelated
  reads, writes and arbitrary execution were denied. This repeated the sandbox
  profile check, not the separate root-launched identity provisioning test.
- AWS vendor payload test enabled: complete native/resource validation, protected
  publication and substitution/writable-resource rejection passed.
- Signed old/new executable test: retained running generation survives racing
  activation. The Homebrew native lazy-load test also passed in the full suite.
- Installed Rust CLI: gh override, ordinary core resolution, invalid mutation
  preflight, unsupported uninstall rejection and protected inventory passed.
  Installed jq calculation, gh version and AWS version commands worked.

## Live local flows

- Blessed Scripts: temporary empty-capability script blessed; ordinary invocation,
  optional AV_RUN re-exec, native av shebang and exact argument preservation passed.
  Changed script refused execution. Reblessing displayed the shebang diff and
  complete script. Revocation succeeded; later execution was refused. Temporary
  script and Blessing were removed.
- GPG: generated a disposable fixture only after its guard confirmed no existing
  GPG configuration/credential/policy would be overwritten. Both policy-authorized
  and interactively approved Git signatures verified with independent GnuPG in a
  temporary repository. An out-of-bundle adapter was rejected.
- Concurrent approvals: synthetic gh disclosure and disposable GPG signing were
  pending together. Denying gh returned no credential and left GPG available;
  approving GPG completed only that signature. Details opened its tool page and
  showed the payload digest and live chain.
- Interruption: killed the helper with a synthetic gh disclosure pending. The
  requester failed without credential output. The app displayed disconnected
  state; Reconnect recovered the helper and pending authority did not survive.
- SSH: malformed enumeration/signing and key-mutation packets were rejected.
  Existing user keys were not replaced or used for a signature in this pass.
- Synthetic gh and GPG fixture credentials and fixture policies were removed.
  Restarted the helper; GPG again showed no key and Blessed Scripts showed no test
  entries. Existing user SSH/AWS/gh credentials and policies were preserved.

## UI finding and fix

The machine Touch ID checkbox remained enabled when the helper disconnected.
It now starts disabled and re-enables only from a successful approval snapshot.
Disconnect also invalidates the gh/AWS approval fetch token, disables decision
controls and dismisses gate editors, so late callbacks cannot restore stale UI.

The fix was built, signed and installed without administrator authentication: the
privileged installer inputs were unchanged. Live helper interruption confirmed
the Touch ID control became disabled; recovery restored its original off value.

Keyboard sidebar navigation, accessible approval/control labels, disclosure
controls and native toolbar placement were inspected. Window-only Command-Q
left the same helper PID running and package IPC functional. Reopening connected
to that helper. Graceful helper termination intentionally closes the main app;
crash-style termination leaves the app available for recovery.

## Performance observations

These are individual samples, not statistically comparable benchmarks:

- Warm signed snapshot round trip: 12.4 ms, versus the stage-one sample of 14 ms.
- Main app: 117,472 KiB RSS, 0.3% sampled CPU; helper: 55,760 KiB RSS, 1.2% CPU.
  Stage one was 93,648/56,528 KiB and 0.0% sampled CPU, with much less functionality.
- Root installer repeated AWS-state reads: RSS rose from 271,648 to 374,176 KiB
  on the first query and plateaued at 376,528 KiB by the tenth. This did not show
  unbounded growth over this short run. Peak verification memory remains an
  optimization target; no new cache or reduced verification was introduced.

## Release checks still outstanding

- Dedicated VoiceOver, display scaling/minimum-size and longer idle/energy checks.
- Actual logout/login startup and recovery, beyond launchd restart and reconnect.
- Real AWS STS/role/MFA account scenarios. No real credentials were exercised for
  external account requests during this pass.
- Fresh live SSH authentication was not repeated; prior user-confirmed SSH testing
  and automated signature/authorization tests remain the evidence for success.
- Notarization, clean-machine installation and rollout/migration decisions.

The local implementation is usable; these limitations must remain visible when
assessing readiness to distribute it.
