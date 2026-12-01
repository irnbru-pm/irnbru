# Remove persistent Authorization History from av5

av5 does not retain a persistent log of Authorization Requests and Decisions.
Remove Authorization History, its browsing UI and CLI disclosure surface, and
history-backed activity and retrospective actions. Do not retain the same log
under an internal-only interface. The smaller product prioritizes current
operations and policy over retrospective visibility.

Remove the requirement to persist and verify an Authorization Record before
Secret release. Release still requires a valid Authorization Decision for the
complete request and all applicable identity, integrity, policy, Secret-selection,
and live-request checks. Removing the history write does not bypass those checks
or turn a verification failure into permission.

Retain durable policy, Blessings, credentials, enrollment and other configuration
needed for enforcement. Retain pending-request state, replay protection, timed
grants and denials, live Secret Use tracking, and retained process provenance
according to their own lifetimes. These are operational state, not a substitute
historical request log. The approved reblessing diff still requires the previously reviewed
Blessed Script contents; that snapshot is part of the Blessing review state.

The trade-off is loss of retrospective activity inspection and historical evidence
for debugging. History-backed controls must be removed or deliberately redesigned
around current state; do not silently reconstruct persistence elsewhere. This
decision does not prohibit ordinary operational error diagnostics, but those must
not become a replacement authorization history or expose Secret values.

This deliberately supersedes the shared architecture's record-before-release
invariant for the planned av5 rewrite. Reconcile canonical domain language,
architecture, and positioning for av5 before implementation. It does not change
the shipped av implementation or its current guarantees.
