# Put the engine in a menu bar helper and support Mac approvals

av5 ships a main application and a separate menu bar helper process. The helper
owns most of the operational machinery and authoritative engine state. The main
app obtains its information from the helper through cross-process communication
and presents the tool-centric management UI. Do not duplicate the engine or keep
an independently authoritative copy of policy in the main app.

Build av5's Mac UI directly with AppKit, including the management window and
helper-owned approval notifications, without SwiftUI. This is a product constraint
motivated by Max's experience with SwiftUI performance. Preserve the helper's
ownership of the authoritative model and approval handling. This decision does
not mandate rewriting the iPhone UI.

Use the relevant Axiom skills during implementation, starting with axiom-macos
and following its applicable AppKit guidance. Apply the security, concurrency,
accessibility, performance, and testing skills as their concerns arise. Validate
the resulting behavior; framework choice and skill use alone do not establish
correctness or performance.

The outer app bundle is the main application and hosts the management window.
It launches the menu bar helper. The management window is a view onto the
helper's model, not the owner of that model. The helper owns pending approvals
and presents their compact notifications, including requests from other Macs.
The main app presents full approval details using that same helper-owned model.
Closing the main
window does not stop the helper, its engine, or its approval handling.

Replace intrusive approval windows with small, persistent notifications at the
top right of the screen, stacking as requests arrive without taking keyboard
focus. Notifications are silent. Provide an explicit action to open the main app at that request's full
details. The motivation is to reduce interruption even for infrequent approvals.
Whether these use custom AppKit panels or system notifications remains an
implementation decision; do not assume system notification behavior satisfies
the required persistence and stacking.

Cap the visible notification stack so a burst of approvals cannot cover the
screen. Show an “N more requests” overflow control that opens the main app's
pending requests. Overflow requests remain individually reviewable and retain
their original validity and authorization requirements; hiding them from the
stack neither drops nor approves them. Choose the visible limit during UI design.

Append new requests at the bottom of the visible stack while space remains;
otherwise add them to overflow. Arrivals must not move or reorder existing cards,
so a new request cannot shift an action the user is about to click.

Defer dismiss-without-denying behavior. Do not add a separate dismissal or snooze
control to the initial approval redesign.

Persistence describes presentation while a request remains pending, not an
extension of its validity. Resolved, expired, or canceled requests cannot remain
actionable on either surface. Full details and any settings editor operate on
the same request and helper-owned policy; opening the app does not grant access.
Existing timed controls, authentication rules, and request binding still apply.
The gate-settings sub-modal described below belongs to the full approval detail
view in the main app.

Compact notifications for ordinary access requests offer Allow and Deny directly, showing the Verified
Launcher, requested access, and originating Mac. Keep the full-details action
available alongside them. These actions decide the same bound request as the
full detail view and preserve the presenting Mac's authentication requirements;
using the compact surface does not bypass Touch ID when required.

When remembered approvals are enabled, **Allow** opens a two-minute window for
standard eligible requests. Eligible launchers with a runtime or identity caveat
offer **Allow for 2 minutes** alongside **Allow once**. The notification explains any
library-validation caveat before approval. Keep
**Deny for 2 minutes** in the additional actions. [ADR 0057](0057-two-minute-approval-windows.md)

Include “Configure gate…” under Allow's disclosure indicator. It opens the main
app directly to the gate-settings editor for that pending request's exact
Verified Launcher and Access Level. Opening the editor does not approve the
request; the existing “Save Settings and Approve” action and stale-request
handling apply.

Blessing and reblessing notifications instead offer Review and Deny. Approval
requires opening the full review with the proposed script, requested capabilities,
and, for reblessing, the diff. Do not offer a compact Allow action for these
requests. Carry these requests through the relay to enrolled Macs and iPhone
apps so the user can review and decide on any participating device. Each device
must provide the full review before allowing; the originating Mac accepts the
first valid response and resolves the request across devices. This distributes
the review request, not the resulting Blessing or policy to other machines.

Opening a review on one device does not claim or reserve the request. It remains
available for review and decision on the other participating devices until the
originating Mac accepts a valid decision or the request expires or is canceled.
Concurrent reviews do not change the first-valid-response rule; a review left
open elsewhere cannot submit an effective decision after resolution.

Quitting the main app with Command-Q also leaves the helper running. The menu
bar's “Quit Automic Vault” action stops both processes. Explicitly stopping the
helper must not turn an unresolved request into permission or permit an ungated
fallback while the engine is unavailable.

Start the menu bar helper automatically at login without opening the main window.
Provide a setting to disable automatic login startup. Disabling that setting
does not prevent the user from starting Automic Vault manually.

The process split must preserve the Local Execution Boundary. Engine operations
must not depend on keeping the management window open. Cross-process requests
need authenticated peers, bounded operations, and validation at the helper;
being a UI client does not confer unrestricted authority. The transport, precise
service interfaces remain to be designed. A menu bar helper is not
implicitly a root process; any privileged
installation component remains separately scoped.

Preserve the current av app's crash and recovery behavior rather than introducing
an unconditional restart policy. The inspected implementation registers a launchd
Mach service with RunAtLoad and no KeepAlive rule; reopening the app can recover
an unresponsive instance through its launch-agent handoff. These are source-level
observations from `src/menu-helper/LaunchAgent.plist` and
`handOffToLaunchAgentIfNeeded` in the existing app. Preserve the behavior while
adapting it to separate processes; do not infer an immediate crash restart or
pending-request replay guarantee. Validate lifecycle parity during implementation.

Allow Macs to carry approvals for other Macs through the existing relay as part
of av5. The Mac originating an operation remains responsible for its local
identity checks, policy evaluation, pending request, and enforcement. Another
Mac can present that request and return an Approval; it does not receive the
originating Mac's stored Secret values or execute that Mac's Target.

Preserve the existing relay trust boundary: authenticated, encrypted request and
response envelopes, a response bound to the complete immutable request, rejection
of stale or replayed responses, and the first valid response accepted by the
originating Mac winning. The relay is transport, not authorization authority.
Relay availability must not broaden permission or manufacture an Approval.
The approval presentation must clearly distinguish the originating machine from
the Mac on which the user is responding.

Deliver each remote approval request to every other enrolled Mac in the same
account. The first valid allow or deny response accepted by the originating Mac
resolves the request. Notify the other Macs to dismiss their pending windows;
late responses cannot change the result. Delivery or dismissal may be delayed
by disconnection, but a stale window never restores a resolved request's authority.

Use the same product-specific account root key synchronized through iCloud
Keychain as the iPhone system. Possession of that key supplies the cryptographic
authority; require an explicit enrollment action on each Mac before it participates
as an approval device. Enrollment is an opt-in using the shared-key model, not a
new pairwise trust protocol or a separate key for each Mac. Key availability alone
must not automatically turn on Mac approval participation.

Require biometrics for enrollment where available, with the Mac user's account
password as the fallback when biometrics are unavailable. No button-only
enrollment fallback is permitted. Use system authentication rather than collecting
or storing the account password in Automic Vault. Failed or canceled authentication
must not enroll the Mac; exact biometric unavailable-state handling remains to
be designed.

Preserve configurable Touch ID for approval windows. Each Mac has one local
setting that can require Touch ID when biometrics are available. The setting
applies to every approval window presented on that Mac, whether the request
originated locally or on another Mac. A remote request does not introduce a
separate mandatory authentication policy. The presenting Mac's setting governs
its approval interaction; it is not inherited from the originating Mac.
The password fallback specified above is for enrollment, not a new requirement
for every approval. Preserve existing approval behavior when Touch ID is not
required, and do not silently bypass an enabled biometric requirement on failure.

Preserve account-wide emergency recovery: require system authentication, cancel
pending requests, rotate the approval root key, invalidate previous registrations,
and require remaining devices to enroll again. Defer individual-device revocation.
Key rotation alone cannot exclude a compromised device that retains access to
the shared iCloud Keychain; recovery must also address that account access.
Reconcile
the canonical architecture and domain language before implementing Mac
participation. Sharing this approval key does not imply policy or developer
Secret sync.

Herdr and pi are deferred beyond the MVP under ADR 0009. Deliver GitHub CLI as
the first complete implementation slice through
the helper-owned engine and main-app UI. Remote Mac approval support remains
launch scope; its delivery order remains to be planned. npm installation
protections remain deferred to v6.

The initial implementation also includes the existing SSH Agent Gate and GPG
Signing Gate through the helper-owned engine and new approval surfaces.

Remote handling includes Blessing and reblessing requests and other supported
approval workflows, not only permission for an immediate Secret Use. Agents may
request these reviews, and the user can handle them on enrolled Macs or phones.
Reuse the existing authenticated request/response transport and originating-Mac
enforcement rather than making each receiving device an independent policy owner.

A remote Blessing review must bind the exact script contents, canonical path,
Script Declaration, and authority being requested. The originating Mac validates
that the approved request still matches before persisting the Blessing. Changing
the script or requested authority cannot inherit the earlier Approval. Receiving
clients must present the information necessary for the decision; unsupported
request types cannot be reduced to an unexplained generic allow action.

Reblessing reviews lead with a diff against the previously reviewed Irn Script and
highlight changes to requested capabilities. Make the full proposed script
available in the same review on Macs and phones. The diff must compare the
previously blessed contents with the exact proposed contents bound to the request,
not with a mutable file read later. First-time Blessing reviews have no previous
Blessing to compare and present the proposed script and requested capabilities.

Each decision changes state on the originating Mac. Showing a Blessing request
elsewhere does not sync that Blessing or grant authority on every device. Preserve
the applicable authentication rules for each approval device. Detailed review
layout and the inventory of remaining approval workflows require design.

The helper owns the fixed approval windows and the temporary launcher denials.
The status menu lists each open approval window and lets the user end it.
[ADR 0057](0057-two-minute-approval-windows.md)

Add an action to the approval dropdown that opens the current gate's settings
as a subordinate modal attached to the approval window. Initialize it for the
request's exact Verified Launcher and current Access Level, and expose the
applicable gate settings there. The user can configure a durable Launcher-specific
rule to remain in effect after this approval. This edits that Launcher's rule at
that gate, not the gate's Default Policy or another Launcher's permissions.
Make the persistent effect clear and keep it distinct from the timed controls.

Bind any submitted policy change to the originating Mac, exact gate, verified
Launcher identity, and settings reviewed by the user. Remote presentation does
not turn the change into cross-machine policy sync. Preserve the authentication
requirements for authority changes. Confirming the sub-modal both saves the
reviewed settings and approves the underlying pending request; do not return to
the approval window for a second confirmation. Label the action explicitly with
both effects, such as “Save Settings and Approve.” Canceling the sub-modal does
neither. A separate agent API for proposing arbitrary durable policy changes has
not been agreed.

If another device resolves the request while its settings editor is open, close
the editor without saving its draft and show “Handled on another device.” The
originating Mac must reject a late combined save-and-approve submission without
persisting its settings, even if dismissal has not yet reached the editing device.
Checking that the request is still pending and accepting the combined action
must not race another response into a second policy change.

### Package display snapshot

The menu bar helper retains the latest successful inventory, managed-tool state,
and Homebrew update results in memory across main-window lifetimes. It warms
this snapshot on startup, checks inventory once per minute and Homebrew metadata
once per hour, and refreshes after package mutations. Failed update checks retry
on the next minute tick. Refresh in the window explicitly requests fresh data.
Concurrent requests share a single fetch; a mutation during a fetch discards
that fetch's remaining results and schedules another refresh.

The main window reads the snapshot immediately and polls while visible. It keeps
rows during refresh/failure, shows the last successful update-check time, and only
applies an update result to its matching installed version. The cache is display
information, never publication authority: installation and upgrade requests still
prepare, review, and validate fresh concrete plans. Restarting the helper clears
the cache; this is neither persistent history nor an authorization cache.
