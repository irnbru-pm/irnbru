# Stage four validation

November 5, 2026. Implemented immutable-generation publication and local update
controls under ADR 0016. No Endpoint Security entitlement or extension is used.

`swift test` passes the installation, core and authorization suites. The signed
fixture test runs separately with `python3 Scripts/test-generation-updates.py`.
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
Touch ID setting preserved. Initial replacement of the privileged installer
unregistered the old service but immediate re-registration failed with
SMAppServiceErrorDomain 1. A later retry successfully registered the new installer;
the live UI now reads its installation state and reports v2.103.3 up to date.
Apple DTS documents this re-registration timing bug (forum thread 783539).
The app now retries that specific replacement failure once after two seconds;
user-approval requirements are still handled through System Settings.

Only the artifact in the signed app's reviewed catalog is a candidate. The real
catalog and installed gh are both v2.103.3, so no production upgrade was attempted.
The user confirmed the manual checks passed: approval-free discovery, canceled
and successful biometric enabling, disabling without authentication, per-tool
overrides, and settings persistence after reopening the main window.
Removal and generation cleanup remain disabled.
