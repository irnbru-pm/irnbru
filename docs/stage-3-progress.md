# Stage three implementation status

In progress. The running signed app remains stage two; credential access is not
yet exposed. Do not treat the new module as an integrated authorization service.

The authorization foundation includes the gh classifier and GraphQL parser,
live execution verification, original-parent evidence, isolated Data Protection
Keychain access, gate configuration, consumable pending requests, fulfillment
preconditions, and timed-grant machinery. Ported code comes from the sibling av
repository at `2d88fc02`; no av4 installation or stored data is modified.

Focused tests cover gh disclosure/unknown operations, indirect GraphQL inputs,
argument capture, stale credential revisions, cancellation, consumed/expired
requests, inherited defaults, ancestor denials, runtime requirements, and timed
grant task/operation/expiry boundaries. These are module tests, not evidence of
successful signed credential fulfillment.

## Required signing input

A Developer ID provisioning profile for `com.automicvault.av5.helper`, with
Keychain Sharing, is needed for the helper's private access group
`ZU76A67LGU.com.automicvault.av5.helper`. Existing profiles authorize other App IDs.
No profile or entitlement from av4 should be repurposed to share its credentials.
Created and downloaded on November 5, 2026 from the user's Apple Developer
session. Installed at `~/Library/MobileDevice/Provisioning Profiles/Automic_Vault_5_Helper_Developer_ID.provisionprofile`.
The build validates its App ID, team, expiry, certificate, and allowed group,
then signs the helper with exactly the private AV5 group. No other executable
receives Keychain entitlements.

`scripts/test-keychain.sh` passes against the Data Protection Keychain: the
profile-backed helper role writes/reads/deletes a synthetic value, while the
main-app, installer, and gh roles are denied with missing entitlement. The test
cleans up its value and signed probe. All 33 module tests still pass. A staged
release bundle passes strict/deep signature verification and exact entitlement
checks for all four executables. No real credentials were accessed.

The signing blocker is resolved; the service and UI integration below remain
unfinished. The running installation has not been replaced.

## Remaining stage-three work

- Connect the raw gh XPC protocol to the helper; bind peer execution, bounded
  metadata, selected credential revision, original ancestry, and cancellation.
- Integrate the authorization actor, protected policy persistence, detached
  provenance, script capability narrowing, timed grants, and timed denials.
- Implement compact silent AppKit approvals, full details, Tools, the shared gate
  editor, and Save Settings and Approve. Add per-Mac authentication handling.
- Wire the validated Keychain custody into the running authorization service.
- Run the complete signed gh flow and adversarial cases from the implementation
  plan, including helper loss and concurrent decisions. Use synthetic credentials
  and avoid changing av4 state or making authenticated network mutations.
