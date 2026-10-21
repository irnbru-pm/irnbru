# Put the engine in a menu bar helper and support Mac approvals

av5 ships a main application and a separate menu bar helper process. The helper
owns most of the operational machinery and authoritative engine state. The main
app obtains its information from the helper through cross-process communication
and presents the tool-centric management UI. Do not duplicate the engine or keep
an independently authoritative copy of policy in the main app.

The process split must preserve the Local Execution Boundary. Engine operations
must not depend on keeping the management window open. Cross-process requests
need authenticated peers, bounded operations, and validation at the helper;
being a UI client does not confer unrestricted authority. The transport, precise
service interfaces, process lifecycle, and approval-window ownership remain to
be designed. A menu bar helper is not implicitly a root process; any privileged
installation component remains separately scoped.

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

Mac eligibility, enrollment and revocation, routing between multiple Macs,
approval authentication, and interaction with local approval windows remain open.
Do not assume the existing account-wide iPhone eligibility automatically grants
every Mac approval authority. This is a planned extension beyond the current
companion-device model; reconcile the canonical architecture and domain language
before implementing Mac participation. It does not imply policy or Secret sync.

Herdr is the first complete implementation slice: managed app packaging and
installation, live Launcher recognition, approval flow, and detached-process
behavior. Deliver this through the helper-owned engine and main-app UI. Remote
Mac approval support is also launch scope; its delivery order within that slice
remains to be planned. npm installation protections remain deferred to v6.
