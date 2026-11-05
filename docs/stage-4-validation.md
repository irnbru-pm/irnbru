# Stage four validation

November 5, 2026. Implemented immutable-generation publication and local update
controls under ADR 0016. No Endpoint Security entitlement or extension is used.

`swift test` passes the installation, core and authorization suites. The signed
fixture test runs separately with `python3 scripts/test-generation-updates.py`.
It starts an old Developer ID signed, hardened executable, switches the public
command while deliberately ignoring that process, and verifies that the running
process finishes successfully, new invocations use the new generation, and the
old path still executes the original bytes. Fixtures use a disposable user-owned
prefix, not the real installation.

Filesystem tests cover early and late running-tool deferral, retry of a retained
candidate, stale expected generations, foreign command links, invalid or writable
receipts, rejected verification, and automatic-version classification. Settings
tests cover global inheritance, overrides and authentication on enabling only.

The signed staged app and helper run successfully with the existing stage-three
Touch ID setting preserved. The root installer remains the older registered
build: attempting to unregister/replace it from the staged app returns
SMAppServiceErrorDomain 1 (Operation not permitted). Consequently live update
state and publication through the new privileged protocol are not yet validated.
The new controls fail closed; existing installed gh remains intact. This is an
outstanding integration blocker, not a completed end-to-end stage-four test.

Only the artifact in the signed app's reviewed catalog is a candidate. The real
catalog and installed gh are both v2.103.3, so no production upgrade was attempted.
Successful biometric enabling of automatic updates remains a hardware check.
Removal and generation cleanup remain disabled.
