# av5 incremental implementation plan

Historical delivery plan. The active next steps are the
[irnbru integration plan](../../Planning/irnbru-integration-plan.md), under
[ADR 0022](../ADRs/0022-irnbru-package-manager.md). Remote approvals remain deferred
until the single-Mac product is complete; local Blessed Script review is already
implemented. Homebrew publication, Packages UI, and update discovery are delivered;
manual Homebrew upgrades are implemented and live-verified in the active plan. The stages below preserve their original scope and validation notes.

Build for Apple Silicon and macOS 27 using AppKit and the applicable Axiom skills.
Start with GitHub CLI end to end. Add AWS CLI, SSH Agent Gate, and GPG Signing
Gate in separate increments. The launch scope is [ADR 0009](../ADRs/0009-av5-launch-scope.md);
this plan orders delivery without expanding it.

Each increment ends with a runnable demonstration, focused automated checks,
and a commit. Keep changes small enough to review individually. Reuse reviewed
security behavior where it fits; do not copy the old application's entire engine
or replace working security checks just to make the rewrite look new.

## 1. Establish contracts and a runnable process split

Implemented. See [validation and limits](../Validation/stage-1-validation.md). Stage two initial installation and its live privileged boundary are validated;
see [stage-two validation](../Validation/stage-2-validation.md).

- Reconcile canonical domain language, architecture, and positioning with explicit
  av5 boundaries, preserving the documented av4 behavior. In particular, distinguish
  av5's removal of Authorization History and new companion-Mac support.
- Inventory the shipped gh, aws, SSH, GPG, Blessing, and approval behavior. Turn
  security-relevant cases into a parity checklist with deliberate av5 exceptions.
- Create the main AppKit app and menu helper. The helper owns the model and pending
  requests; the main app reads snapshots and submits bounded commands through
  authenticated IPC. Keep wire data separate from engine authority.
- Implement launch, login startup, window close, Command-Q, menu-bar Quit, and
  recovery behavior. Establish measurements for startup, idle resource use,
  approval presentation latency, and authorization latency before optimization.

**Demonstration:** opening and quitting the management app leaves the helper
working; menu-bar Quit stops both. The app visibly handles a disconnected helper.
**Checks:** unauthorized IPC peers and malformed commands are rejected; missing
engine state cannot authorize an operation. Validate lifecycle on a signed build.

## 2. Install managed gh

- Implement the narrow privileged installer from [ADR 0012](../ADRs/0012-protected-catalog-installation-ownership.md).
  Keep acquisition and preparation unprivileged. Use verified inputs, root-owned
  versioned prefixes, protected command exposure, and receipts sufficient to
  identify the installed generation.
- Review the exact gh distribution or Isotope required to preserve current
  credential handling. Preserve suitable vendor signatures; retain only necessary
  upstream patches. Do not assume a vendor binary supplies AV integration.
- Show gh installation state and an install action. Leave removal unavailable;
  preserve stored credentials and policies when removal is implemented later.
- Prove running-tool detection and launch-versus-replacement synchronization
  before claiming safe update/removal behavior. This is an engineering proof
  point, not permission to introduce machine-wide execution control.

**Stage-two boundary:** initial installation only. Removal and updates stay
disabled pending stronger running-tool enforcement, per [ADR 0014](../ADRs/0014-stage-two-install-only-authority.md).

**Demonstration:** install gh and invoke it normally. Removal must be refused.
**Checks:** wrong signer/digest, substituted staging inputs, symlinks, command
conflicts, unauthorized destinations, interrupted publication, ordinary-user writes,
and unconditional removal refusal. Runtime archive extraction is not present. Failure preserves the prior
working installation. No package code runs with general root write authority.

## 3. Complete the local gh credential and approval flow

Implemented and locally validated. See [stage-three validation](../Validation/stage-3-progress.md)
for the delivered controls, signed tests, and remaining validation limits.

- Implement live Launcher and Target verification, credential selection, policy
  evaluation, and fulfillment in the helper. Preserve gh's shipped semantics.
  Keep scoped installation authority separate from credential authority.
- Build the tool detail page and shared gate editor, including inherited defaults
  and explicit Launcher overrides. Secret values are not disclosed by navigation.
- Add silent, compact AppKit approval notifications at the top right. New arrivals
  join the bottom or overflow without moving existing cards. Show identity,
  requested access, and originating Mac; provide full details in the main app.
- Add Allow/Deny, disclosure indicators for timed actions, and Configure gate.
  Implement the combined Save Settings and Approve transaction and stale-request
  rejection. Preserve per-Mac authentication settings.
- Retain timed grants/denials, live request state, provenance, and replay defenses.
  Do not introduce persistent Authorization History.

**Demonstration:** a supported Verified Launcher uses managed gh to request
protected credential access; the user allows, denies, or configures its gate.
**Checks:** identity mismatch, changed request, canceled requester, expired grants,
authentication failure, helper loss, and concurrent decisions fail safely. Verify
compact and full-detail surfaces act on the same request and rules. Measure the
complete path with a signed build; test keyboard and VoiceOver interaction.

## 4. Complete managed update behavior

Updates use [immutable generations](../ADRs/0016-immutable-generation-updates.md).
Publish complete verified generations, atomically switch the command link, and
retain all old generations. Removal and cleanup remain disabled. No kernel or
system extension is required. Candidates initially come from the signed app's
reviewed catalog; upstream release discovery is not implemented.

- Add approval-free update discovery and verified publication using the installer.
- Implement an initially-off global automatic-update default, inherited by new
  tools, with per-tool overrides. Require biometrics to enable, or system account
  password when unavailable; disabling requires neither.
- Automatically apply eligible minor/patch updates only. Show major upgrades on
  the tool page; clicking Update approves the displayed version without a second
  confirmation. Keep all artifact verification and operation binding.
- Defer updates when a running managed tool is observed. Scans are advisory;
  retention preserves safety across racing launches. Automatic attempts retry and
  recheck current policy. Do not kill processes or apply an old opt-in after it
  has been disabled. Define conservative classification for upstream releases
  whose version scheme cannot reliably distinguish major upgrades.

**Demonstration:** enable updates, defer one during a running tool, then apply it
after exit; separately initiate a major upgrade from Tools.
**Checks:** policy changes during a deferred attempt, release substitution,
concurrent launch, interrupted upgrade, and failed verification preserve safety
and the installed working generation.

## 5. Add AWS CLI

Implemented locally; [validation](../Validation/stage-5-validation.md) records the live
installation and denial checks. Real-account `sts get-caller-identity` passed
with the explicitly imported credential. Role assumption and MFA remain manual.

- Integrate its complete multi-file distribution as one protected generation.
- Port existing credential selection, command classification, and authorization
  behavior; use the same installer, Tools UI, and approval engine.

**Demonstration:** managed aws completes representative permitted operations and
prompts or denies where existing policy requires it.
**Checks:** parity against existing AWS credential and command-policy tests,
runtime/resource integrity, and failed multi-file publication.

## 6. Add SSH Agent Gate, then GPG Signing Gate

SSH and GPG signing are implemented locally as separate increments. See
[SSH validation](../Validation/stage-6-ssh-validation.md) and [GPG validation](../Validation/stage-6-gpg-validation.md).
The real-key GPG approval/Touch ID check remains manual.

Deliver these as separate reviewable increments. Preserve existing credential
formats, signing semantics, policy defaults, and provenance requirements. Adapt
the integrations to the helper and shared approval UI; do not expand into general
SSH/GPG package management.

The SSH agent now enrolls encrypted keys from `~/.ssh`, storing only passphrases,
with path/fingerprint/file-content binding and a key-status table; see
[ADR 0049](../../adr/0049-file-backed-ssh-keys.md). Legacy custody entries are preserved. Enabling the agent also configures
`~/.ssh/config`, with reversible routing and backups ([ADR 0050](../../adr/0050-ssh-agent-client-configuration.md)).
A future opt-in direction is to move a private key into Keychain and replace its
file with an SSH-compatible public-key reference/stub. That requires explicit
backup/recovery and compatibility design and is **not implemented initially**.

**Demonstrations:** SSH authentication through the AV agent; Git signing through
the existing GPG-compatible command path.
**Checks:** request/credential binding, malformed input, unsupported signing
operations, ineligible callers, cancellation, and credential isolation. Reuse
the shipped SSHAgent and GPGSigning test cases as behavioral evidence.

## 7. Add remote Mac approvals and full Blessing reviews

- Preserve the existing encrypted relay protocol and iPhone behavior while adding
  explicitly enrolled Macs. Use the iCloud Keychain account root key and the
  agreed enrollment authentication. Keep enforcement on the originating Mac.
- Fan requests out to participating devices. Bind responses to exact immutable
  requests; accept the first valid response and dismiss other presentations.
- Support Blessing/reblessing review on Macs and iPhone apps. Show full contents
  and capabilities, leading with a diff for reblessing. Compact notifications
  offer Review/Deny, never a shortcut Allow. Opening review reserves nothing.
- Carry the combined gate-setting action through the same request-bound path.
- Preserve account-wide authenticated recovery, key rotation, registration
  invalidation, and re-enrollment. Document that retained iCloud account access
  must also be addressed for a compromised device. No individual-device
  revocation promise.

**Demonstration:** approve and deny across two Macs and an iPhone; review a script
change remotely; resolve a request while another device is editing its settings.
**Checks:** replay, stale response, simultaneous decisions, offline receivers,
relay reconnect/restart, changed script, unsupported review types, enrollment
failure, and old-key use after recovery. Secret values never travel via relay.

## 8. Verify the MVP as a product

- Exercise the four supported integrations together, including concurrent
  requests, capped stacks, remote reviews, tool updates, and helper recovery.
- Confirm omitted features are absent: Varlock integration, Secret Proxies,
  Homebrew hardening, generic Launcher Bundle enrollment, SHA enrollment,
  persistent Authorization History, herdr/pi packaging, and npm protections.
- Audit signing, runtime protection, installer boundaries, IPC, secret routing,
  accessibility, and error diagnostics. Compare performance with stage 1's
  measurements; investigate regressions before declaring the rewrite faster.
- Keep av4 support intact. Existing-user migration remains a separate design
  task before a rollout that transfers or replaces existing state; testing av5
  must not silently adopt or overwrite av4 installations or credentials.

## Existing implementation reference points

The sibling av repository supplies behavioral references, not an instruction to
copy its architecture wholesale:

- `src/menu-helper/Sources/ApprovalCore/ApprovalRelayClient.swift` and its tests.
- `src/menu-helper/Sources/MenubarHelperCore/AuthorizationFulfillmentTransaction.swift`,
  `AuthorizationDecisionReuse.swift`, `TemporaryAccessGrant.swift`,
  `GatePolicyRegions.swift`, and `BlessedScripts.swift` with their focused tests.
- `AWSCredentials.swift`, `AWSReadOnlyCommandPolicy.swift`, `SSHAgent.swift`,
  and `GPGSigning.swift` in that same module and corresponding tests.
- `src/menu-helper/Sources/MenubarHelper/SSHAgentRuntime.swift` for runtime integration.

Implementation choices such as the exact IPC schema, installer registration,
on-disk generation layout, and notification stack limit are engineering work.
Escalate only choices that change agreed product behavior or security boundaries.

## Future secret storage visibility

- Show each stored secret's actual iCloud Keychain sync eligibility and Keychain
  accessibility class. General settings are creation defaults, not a description
  of existing secrets. Distinguish sync eligibility from confirmed cloud delivery.
  See [ADR 0053](../../adr/0053-new-secret-keychain-defaults.md).

## Verified launcher helper exceptions

Verified Launchers lists endorsed helpers under their parent. Add Helper scans
the signed bundle and lets the user review one executable at a time. Runtime
exceptions and permission to run outside the bundle are saved with the selected
helper’s signing identity. A changed runtime exception requires fresh approval.

Existing endorsements remain selected. When upgrading an old bundle-wide library-validation approval, IrnBru verifies
the installed bundle and carries it forward for already endorsed helpers that
disable library validation. New helper exceptions are confirmed during enrollment.
Detached-process permission remains a launcher setting.
