# Stage three implementation status

In progress. A signed development build now connects the managed gh Isotope to
helper-owned credential custody and manual approval. The main app shows pending
requests and live launch-chain details; the helper presents silent, compact
approval cards. This is not yet the complete stage-three policy experience.

The authorization foundation includes the gh classifier and GraphQL parser,
live execution verification, original-parent evidence, isolated Data Protection
Keychain access, gate configuration, fulfillment preconditions, and timed-grant
machinery. Ported code comes from the sibling av repository at `2d88fc02`; no
av4 installation or stored data is modified.

## Current authorization boundary

The raw gh XPC service accepts only the expected signed gh identity, running
from the managed installation. Each message's kernel audit token is matched to
the captured execution (PID, execution version, user, and audit session). This
uses the macOS libxpc `xpc_dictionary_get_audit_token` SPI, isolated in CProcessInfo;
compatibility must be verified on every supported OS release. It is not inferred
from caller-supplied fields. Live arguments, ancestry, selected credential and
policy revisions are revalidated before fulfillment. Disconnects, process exit,
expiry, and consumed decisions fail closed. UI snapshots contain metadata only.

Every credential use, save, or delete currently requires manual approval unless
policy denies it outright. Automatic authority is deliberately disabled until
script-capability narrowing and retained provenance are integrated. The internal
combined configuration action is not exposed in the UI yet.

## Signing and validation

A dedicated Developer ID provisioning profile for `com.automicvault.av5.helper`
was created November 5, 2026. It is installed at
`~/Library/MobileDevice/Provisioning Profiles/Automic_Vault_5_Helper_Developer_ID.provisionprofile`.
The build validates its App ID, team, expiry, certificate, and allowed group,
then signs the helper with exactly `ZU76A67LGU.com.automicvault.av5.helper`.
No other executable receives Keychain entitlements; av4 credentials are separate.

`scripts/test-keychain.sh` verifies synthetic write/read/delete custody and denial
of the main-app, installer, and gh roles. `scripts/test-gh-ipc.sh` checks unsigned,
wrong-identity, and signed-but-unmanaged clients. Module tests cover stale
revisions, cancellation, consumed/expired decisions, classification, inherited
denials, runtime requirements, and timed-grant boundaries.

Live signed tests use only a synthetic credential under an isolated gh config
for `av5-integration.invalid`, with no authenticated network calls. Allow returned
exactly the synthetic value; Deny returned no value; terminating the requester
removed its approval. These checks do not establish that all mutation,
authentication, or automatic-policy paths are complete.

## Remaining stage-three work

- Integrate retained provenance, script capability narrowing, timed grants and
  denials, and visible controls for their lifetime.
- Finish the Tools and shared gate editor, including Save Settings and Approve,
  and per-Mac authentication settings. Authentication handling exists but its
  settings UI and end-to-end biometric validation remain outstanding.
- Validate live save/delete/refresh, helper loss, concurrent decisions, and the
  remaining adversarial cases from the implementation plan with synthetic data.
- Complete the signed end-to-end experience before marking stage three complete.
