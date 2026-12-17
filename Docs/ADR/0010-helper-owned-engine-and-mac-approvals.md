# 0010. The menu bar helper owns local approval

The main app presents accounts, policies, packages and pending requests. Closing its windows must leave credential gates available to command-line clients. The per-user menu bar helper therefore owns the approval engine and the private Data Protection Keychain group. The app obtains display data and requests changes over authenticated XPC. The root installer installs and activates packages in the shared prefix. Root installation authority and per-user credential authority belong to different processes.

IrnBru uses the Developer ID team `ZU76A67LGU` and the `dev.mxcl.irnbru` family of signing identities. Each service authenticates its own callers and limits the operations they may request. A command name, bundle identifier string or environment variable alone cannot establish the identity of a live caller. A package installation grants no ongoing permission to use a credential.

The helper evaluates the requested operation, credential, gate policy and live caller. The user can require machine authentication on this Mac. An unanswered request may wait while its requester and authority remain valid. A disconnect, cancellation or changed authorization state can still invalidate the request. The configurable timer applies to reuse *after* approval. It does not limit how long the user has to answer. [Approval windows](0057-two-minute-approval-windows.md)

Keep credentials, policy and blessings as protected state. Keep pending approvals and timed grants in memory. IrnBru has no persistent authorization history. A package recovery journal exists to finish an interrupted filesystem change. It serves a different purpose from a record of credential use.

This boundary covers cooperating managed tools and the protected install prefix. Other executables can run on the Mac. A permitted tool can act with the rights of the credential it receives. Cross-device approval requires a separate decision about enrollment, request identity and who can answer for the originating Mac.

[Request ledger](../../Sources/IrnBruAuthorization/RequestLedger.swift) · [Helper services](../../Sources/IrnBruHelper) · [Secret storage defaults](0053-new-secret-keychain-defaults.md)
