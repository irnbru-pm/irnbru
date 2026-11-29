# Behavior to preserve while implementing av5

Reference: sibling av repository at `0fc042f8` (canonical documentation reconciliation;
no av4 implementation changes). These are implementation acceptance cases, not
claims that stage 1 already implements credential handling.

| Area | Preserve and verify | Existing evidence |
| --- | --- | --- |
| Identity | Live execution identity, designated requirement, runtime protections, exact Target and original ancestry; paths/icons never grant authority | `docs/domain-language.md`, `LiveExecutableValidation.swift` |
| gh | Protected token save/read/delete and refresh paths; full operation metadata; visible denial; no missing-service credential fallback | [gh keyring](https://github.com/irnbru-pm/gh-cli/tree/irnbru/internal/keyring), AV fork credential routing |
| AWS | Profile/value selection and reviewed command classification; unknown operations do not inherit read-only authority | `AWSCredentials.swift`, `AWSReadOnlyCommandPolicy.swift` and tests |
| SSH agent | Exact public-key digest selects credential and independent gate; original live ancestry; authentication-only signing; no arbitrary signing or key mutation | `SSHAgent.swift`, `SSHAgentRuntime.swift`, `SSHAgentTests.swift` |
| GPG signing | Git-compatible signing, alternate credential rules, no private key/passphrase returned to Git, in-bundle executable resolution | `GPGSigning.swift`, `GPGSigningTests.swift` |
| Temporary access | Fixed two-minute window, exact launcher execution and permission, task context narrowing, denial threshold | `TemporaryAccessTests.swift`, [ADR 0057](../../adr/0057-two-minute-approval-windows.md) |
| Blessings | Exact script and declarations; narrowed inherited capabilities; changed/revoked script loses authority; retained old contents for diffs | `BlessedScripts.swift` and tests |
| Fulfillment | Complete immutable request, validated inputs and live request recheck before release; every failure fails closed | `AuthorizationFulfillmentTransactionTests.swift` with av5 history exception |
| Relay | Encrypted request-bound responses, first valid response wins, replay/stale rejection, reconnect behavior, account-wide recovery | `ApprovalRelayClient.swift` and tests; architecture |
| Lifecycle | RunAtLoad without KeepAlive; launch-agent handoff and explicit recovery; helper survives window/app close | `LaunchAgent.plist`, `handOffToLaunchAgentIfNeeded` |

Paths without a prefix above are in av's `src/menu-helper/Sources` or corresponding
`Tests` modules. Resolve against the actual version when porting; do not blindly
reuse tests that depend on removed product behavior.

Deliberate differences: AppKit process split, compact silent approvals, Mac relay
participants, root-owned managed catalog, no persistent Authorization History or
record-before-release step, no Varlock/Secret Proxies/Homebrew hardening/generic
Launcher Bundle enrollment. Retain operational state and validation. Preserve
av4 on disk; migration is not part of stage 1.

Signed integration validation must eventually include authentication failure,
wrong signer, debug entitlements, peer replacement, changed requests, cancellation,
expiry, simultaneous approvals, helper loss, and generation replacement races.
Stage 1 covers its management protocol only; later stages add real gate cases.
