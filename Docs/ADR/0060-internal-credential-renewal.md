# 0060. Authorize credential use and distinguish explicit renewal

IrnBru protects credentials from other processes and controls where a
verified Isotope may apply them. The Isotope owns the provider session.
A token expiring while reading account details does not change the user's
intent or the access level of the command.

## Decision

- **Explicit intent requires review.** A user asking to renew, sign in,
  change scopes, switch accounts, sign out or revoke credentials is asking
  to change authentication state. For example, `gh auth refresh` requires
  approval even with a matching write grant. One reviewed operation may
  cover the expected exchanges for that invocation.
- **Internal renewal follows authorized use.** When `railway whoami` or
  `gh pr list` uses an existing session and the signed client renews it,
  saving that renewal needs no second decision. This applies whether
  standing policy or a human authorized the use. Credential disclosure
  retains its own gate. No new standing access level is introduced.
- **Keep the exchange boundary.** Every request passes through the helper.
  Require a successful release to this exact live execution, task, launcher,
  gate, policy, account and destination. Match the original bytes and,
  where available, revision. Validate the current installation and original
  record again before commit. A missing record, deletion, changed context
  or unrecognized transition never qualifies as an internal renewal.
- **Retire stale grants.** Record the renewal in history. Invalidate grants
  to the prior record. With reuse enabled the same invocation may reread
  the exact result of its own change within its original bound. A readback
  grants no additional sign-in, change of account or deletion. Ending a
  grant cannot undo a completed write or recall a released credential.

The helper relies on the signed, reviewed client to conduct the provider
exchange. Opaque token bytes alone cannot establish the provider identity
or granted scopes. Check stable metadata where present and restrict shared
cache updates to existing identities. Keep individual review when the
adapter cannot distinguish a renewal safely. Never infer authorization
from a CLI-supplied description, a PID alone or the presence of a save.

See [approval windows](0057-two-minute-approval-windows.md) and the
[Isotope audit](../Planning/isotope-auth-approvals.md).
