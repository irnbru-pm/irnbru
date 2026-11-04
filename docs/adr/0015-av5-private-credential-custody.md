# Keep av5 credential and policy custody private to its helper

Stage three uses a new Data Protection Keychain access group,
`ZU76A67LGU.com.automicvault.av5.helper`. Only the menu helper receives that
entitlement, backed by a matching Developer ID provisioning profile. The outer
app, privileged installer, and managed gh executable receive no Keychain group.
This preserves the existing helper-owned authority model while allowing av4 and
av5 to run independently. Migration and Secret Synchronization remain separate
work; initial av5 values are local and device-only.

Credential requests bind the selected value's revision, complete operation,
live Target execution, original ancestry, and current policy. Human approval
must not release a different value or apply settings to an expired, canceled,
or already-resolved request. Keychain failures fail closed; no plaintext or
legacy-Keychain fallback is introduced. Tool navigation returns metadata rather
than Secret values. Installation authority never implies credential authority.

Implementation and signed validation are tracked in
[stage-three progress](../stage-3-progress.md); this ADR is not a claim that the
running stage-two application already implements these flows.
