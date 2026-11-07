# Per-tool authorization table — 2026-11-07

AV4's `SecretGateDetailView`, `GatePolicyTable`, `GatePolicyTrack`, and
`GatePolicyRegions` are the visual and interaction reference. AV5 renders the
same table directly inside GitHub CLI, AWS CLI, SSH Agent (per selected key),
and GPG Signing. There is no separate Authorization Gates navigation section
or enclosing gate card. The implementation is AppKit, without SwiftUI hosting.

The port preserves the Default Policy row, Verified Launcher rows, access-level
columns, green/neutral/red regions, separate draggable handles, keyboard and
accessibility adjustments, Edited markers, Revert, and per-change Review/Apply.
AWS omits Local Write and names its highest level Elevated Secret Application;
GPG has one signing column; SSH uses Approval Required / Allow Authentication /
Deny. Unknown operations have a denial-only column for GitHub and AWS.

## Security adaptation

The UI submits existing `GateEdit` requests to the authenticated helper. It does
not write policy storage or perform authorization itself. The helper continues
to authenticate every policy edit, check the revision again after authentication,
and validate tool-specific restrictions. Therefore the review copy describes
AV5's stricter authenticate-every-edit behavior rather than AV4's selective
approval rules.

Drafts change one field at a time. Editing denial preserves inherited access,
runtime requirements, and detached-process settings. Each reviewed change is
applied separately. After a successful application, remaining drafts survive
only when the returned policy matches the expected result; an unrelated policy
revision discards drafts and requests fresh review. No policy is saved merely
by dragging, navigating, or opening/closing Review Changes.

Launcher settings retain AV5's runtime and per-launcher detached-process editor.
AV4's helper associations, descendant overrides, independent enrollment, and
rule deletion are not copied as nonfunctional controls: AV5 has no corresponding
management operations yet. No enforcement or wire protocol was expanded by this
UI port.

## Validation

- 70 Swift tests pass, including new boundary mapping, field-only edits,
  inherited access preservation, stale revision rejection, and signing presets.
- Release build and strict deep signature verification pass.
- Inspected the actual AV4 table and all four embedded AV5 tool tables.
- Verified repeated keyboard adjustments retain focus, separate allow/denial
  drafts, two-change review, Done preserving drafts, and Revert restoring policy.
- Dragged GPG's allow handle, observed an unapplied Allow Signing draft, then
  reverted. Tested SSH's Deny selection as a draft and reverted it.
- No user policy or credential was changed. Successful authenticated Apply and
  a full VoiceOver audit were not exercised in this UI validation.
