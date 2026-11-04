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
The profile has been requested from the user; its path is not yet available.

## Remaining stage-three work

- Connect the raw gh XPC protocol to the helper; bind peer execution, bounded
  metadata, selected credential revision, original ancestry, and cancellation.
- Integrate the authorization actor, protected policy persistence, detached
  provenance, script capability narrowing, timed grants, and timed denials.
- Implement compact silent AppKit approvals, full details, Tools, the shared gate
  editor, and Save Settings and Approve. Add per-Mac authentication handling.
- Add helper-only signing entitlements and profile validation, then verify actual
  Keychain save/read/delete under the signed helper and denial for other roles.
- Run the complete signed gh flow and adversarial cases from the implementation
  plan, including helper loss and concurrent decisions. Use synthetic credentials
  and avoid changing av4 state or making authenticated network mutations.
