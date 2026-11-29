# Stage three: local gh credentials and approvals

The ten-minute grant described in this historical validation was superseded by [ADR 0057](../../adr/0057-two-minute-approval-windows.md).


Implemented and locally validated on macOS 27.2, November 5, 2026. The signed
menu helper owns credentials, policy, pending decisions, temporary state, and
fulfillment. The main AppKit app is an authenticated view/controller. av4 remains
independent and unchanged.

## Delivered

- Managed gh token read, save, and delete use AV5's private Data Protection
  Keychain group. The generic opaque-value path also carries gh's refreshable
  credential representation; AV5 does not reinterpret OAuth token contents.
- Live Target identity, exact managed generation, kernel message audit token,
  arguments, original ancestry, selected value revision, and policy revision
  bind every request. Revalidation immediately precedes fulfillment.
- Read Only defaults and explicit Launcher overrides, runtime requirements,
  inherited ancestor denials, and per-Launcher detached-process settings.
  Unknown operations never gain automatic authority from Full Access.
- Memory-only provenance binds retained authority to still-live executions.
  Detached use requires that Launcher's explicit opt-in and current policy;
  restarting the helper loses retained authority and temporary grants.
- Silent, stable top-right approval cards and full details in the tool view.
  Both use the same request IDs and shared AppKit gate editor. The combined
  action changes only the reviewed Launcher's rule and approves that request.
  Stale editors close without saving. Policy changes invalidate existing grants.
- Ten-minute task-scoped Write Access, with a persistent helper-owned display,
  orange menu indicator, extension, pause/resume, and End controls. Pause also
  suspends authority. Credential mutations, disclosure, and unknown operations
  cannot borrow these grants.
- Two-minute Launcher denials after repeated prompts, with the existing access
  threshold semantics. New denials also block already-pending matching requests.
- Per-Mac Touch ID preferences in protected policy storage. Enabling proves
  biometric authentication; disabling authenticates under the old preference.
  Lockout, cancellation, and failed authentication cannot silently approve.
- Single-consumer decisions, replay rejection, bounded queues, expiry,
  disconnect cancellation, helper-loss failure, and no persistent history.

Blessing review, script registration and capability-bearing executions belong
to stage seven. This local gh service accepts no script/Capability claims or
execution-registration operations, and does not import av4's Blessing state.
Ordinary scripts inherit their verified execution context; they gain no separate
script authority. This must remain fail-closed when script registration is added.

## Signing boundary

Only `com.automicvault.av5.helper` receives
`ZU76A67LGU.com.automicvault.av5.helper`, through its dedicated Developer ID
profile. The main app, installer, and gh receive no Keychain access group.
Profile material is local and uncommitted. No av4 credentials are shared.

Raw gh XPC additionally verifies the kernel message's PID, execution version,
UID and audit session. `xpc_dictionary_get_audit_token` is a libxpc SPI isolated
in CProcessInfo; verify that dependency on every supported OS release.
UI snapshots contain metadata, never Secret values.

## Validation

All 38 automated tests pass. They cover classification, immutable installation,
IPC/lifecycle contracts, stale revisions, cancellation, consumed/expired requests,
scoped edits, denial thresholds, retained-provenance lifetime, explicit detached
opt-in, runtime requirements, and grant task/operation/expiry boundaries.

Signed integration tests used only an isolated gh configuration and synthetic
credentials for `av5-integration.invalid`:

- Allow returned exactly the fixture; Deny and biometric cancellation returned
  no value. Touch ID enrollment succeeded on this Mac and remains enabled.
- `gh auth switch` exercised credential read, delete, and save. A write grant did
  not remove mutation prompts. No plaintext credential fallback was added.
- A matching write reused the temporary grant; pause restored approval. Read Only
  policy allowed reads while higher-threshold denials continued to block disclosure.
- Two-minute denial dismissed pending matches and rejected new ones without a
  prompt. Concurrent responses consumed the request once; replay was rejected.
- Canceling the requester dismissed an open gate editor without saving. The
  combined action saved an inherited Read Only Launcher rule and approved only
  the reviewed write. Its policy change canceled the prior temporary grant.
- Helper termination with a pending request failed closed; recovery preserved
  credentials/policy and cleared memory-only authority.
- Unsigned, wrong-identity, and signed-but-unmanaged gh clients were rejected.
  Unentitled main-app, installer and gh roles cannot read the private Keychain.
- AppKit accessibility inspection verified named controls, pending request details,
  timed-action menus, and the subordinate settings sheet. Cancel has an Escape
  shortcut; no automatic Allow keyboard shortcut is installed.

HTTP test commands used a closed loopback proxy so no authenticated request left
the machine. No real credential was read or remote OAuth refresh performed.
Synthetic credentials and temporary grants/denials were removed afterward. The
combined-action test leaves an explicit Codex rule inheriting the Read Only
default, with Hardened Runtime required and detached access disabled.

One warm signed sample showed the request in the helper snapshot within 248 ms;
denial and CLI completion took 30 ms. These include test-process startup and are
observations, not a latency guarantee or a statistically meaningful benchmark.

## Repeating checks

- `swift test`
- `Scripts/test-keychain.sh` — isolated synthetic custody/entitlement checks.
- `Scripts/test-gh-ipc.sh` — caller rejection checks against the running helper.
- `Scripts/stage-three-probe.sh snapshot` — signed metadata-only state check.
  Action modes are limited to requests for the synthetic `.invalid` fixture;
  unattended allow modes refuse to run when Touch ID is required. `race` sends
  competing denials and requires exactly one consumed decision.
- `Scripts/test-keychain.sh seed-gh` / `delete-gh` manage the fixed synthetic
  fixture. Cleanup refuses to delete a value that is not the known fixture.

Detached matching, timeout expiry and runtime-mismatch coverage include module
checks; no claim is made that every adversarial process topology has been
exercised on hardware. Migration, live Blessings, other tools and remote
approvals remain their separate planned stages. Tool update/removal remains
unavailable pending stronger running-tool enforcement.
