# Command approvals and follow-up review for #56

The [first comparison](vault-rc1.md) exercised policy boundaries, temporary
grants and cancellation. It did not resubmit the same read after Allow once.
The [Railway test](railway-67.md) exposed that omission. This follow-up uses
the Railway 5.75.0 revision 5 pin on IrnBru base `3341bd32` and Vault 5.1
at `d8e7bb71`.

## What carries over

[Vault ADR 0018](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/docs/adr/0018-reuse-exact-authorization-decisions.md)
and its [decision cache](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/src/menu-helper/Sources/MenubarHelperCore/AuthorizationDecisionReuse.swift)
distinguish an identical read from an explicit denial of the requesting execution.
IrnBru implements that distinction in [ProcessDecisions](../../Sources/IrnBruHelper/ProcessDecisions.swift)
and [ToolApprovals](../../Sources/IrnBruHelper/ToolApprovals.swift).

- Allow once can cover repeated reads from one verified CLI execution for
  five minutes at most. Hits never extend that deadline. The helper checks
  the process generation, full command evidence, working directory, task,
  launcher, scripts, policy, credential, operation context and destinations.
  OAuth compares a digest of the session record. The helper revalidates and
  fulfills each request independently. Neither the credential response nor a
  biometric result is replayed. The cache retains at most 128 read approvals
  per tool and may evict the oldest early.
- A user's Deny blocks further requests by that same execution at the tool,
  even for a different credential. It also rejects queued siblings. Policy
  denials, cancellations and disconnects do not create a process denial.
  Signing and the Git credential protocol are excluded. A PID alone never
  establishes identity. Expired entries and dead executions are pruned.
- IrnBru honors the user's reuse preference for positive decisions.
  Turning it off clears existing decisions. Credential writes and deletions
  require separate review. SSH and GPG continue to use their own signing
  rules. IAM and sensitive STS requests require fresh one-time review.
  Timed launcher grants remain separate. The five-minute cap never limits
  how long a pending prompt can wait.
- The Railway launcher also retains its local stop after a failed broker
  response. This protects older helpers. The helper tests exercise denial
  directly so this fallback cannot hide a failed reuse check.

## Verification

Two disposable macOS 27.2 Tart guests, synthetic accounts only. In the
[first fixture](../../Tests/Integration/RevocationProbe.swift), signed processes
stayed suspended during direct helper checks. For each row the first read
was approved once, an independently prepared repeat succeeded without a
prompt, and another live process with the same arguments required review.
Changing the session record or clearing decisions brought back review.
After explicit denial the first execution could no longer obtain a new prompt.

| Isotope | Representative arguments |
| --- | --- |
| GitHub | pr list |
| AWS | s3 ls through a role. IAM list-users required fresh review |
| Keyring | get fixture account |
| Railway | status |
| Azure | group list |
| Firebase | projects:list |
| Vercel | list |
| Cloudflare | zones list |
| Google Cloud | projects list |
| DigitalOcean | compute droplet list |
| Supabase | projects list |
| Fly | status -a alpha |

All twelve guest jobs exited zero. GitHub also covered concurrent reads,
concurrent rejection, turning reuse off and the prior live XPC revocation
controls. [Local tests](../../Tests/IrnBruHelperTests/ProcessDecisionTests.swift)
cover expiration at 300 seconds, changed context, revocation, exit and
exclusions. Local suites passed 224 authorization, 93 helper and 145 app tests.

The second guest ran the [Railway XPC fixture](../../Tests/Integration/RailwayApprovalProbe.swift)
through the installed signed command and visible AppKit approval card.
For both unset and explicit production, whoami went from four visible
requests to one. Four denial cases still showed one prompt each.
Unsupported environments showed none. The TLS listener saw only
backboard.railway.com on loopback and rejected the handshake. There was no
live provider authentication. The other ten tools have direct helper
evidence here, without a full test of each worker's IPC.

## Other differences worth deciding

These are source comparisons. The first two deserve behavior checks before
a release decision. They are independent of credential scanning and migration.

1. **Session changes and display sleep.** Vault's [handlers](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/src/menu-helper/Sources/MenubarHelper/main.swift#L231-L251)
   abort the active prompt and end temporary access grants on session
   deactivation or display sleep. IrnBru checks console state for specific
   [AWS interactions](../../Sources/IrnBruHelper/AWSService.swift).
   No equivalent general lifecycle handler was found. Test sleep, lock and
   user switching separately, including an in-flight decision. Preserve the
   intended availability of policy-authorized background CLI work. Vault's
   handlers do not demonstrate eviction of its separate process cache.
2. **Warnings about changed targets.** Vault [compares path, resolved path and signing team](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/src/menu-helper/Sources/MenubarHelperCore/ApprovalTargetObservation.swift)
   with a prior approval and identifies writable locations. IrnBru
   [checks current identities](../../Sources/IrnBruAuthorization/ExecutionIdentity.swift)
   and protects managed installations. Test whether any supported launcher
   or script can change unexpectedly while still passing those checks.
   Limit warnings to actionable changes. Routine signed upgrades should
   not train users to ignore them.
3. **History after restart.** IrnBru's GateHistory retains 50 events
   across gates in memory. Vault has [encrypted rolling history](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/docs/adr/0047-encrypted-rolling-authorization-history.md).
   Longer retention helps explain unattended decisions but adds sensitive
   metadata on disk. Decide privacy and retention requirements first.
4. **Grant controls.** Vault supports [suspension and extension](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/docs/authorization.md#temporary-access-grants).
   IrnBru supports ending grants and configurable rolling durations.
   Consider pause only if users need to step away without ending a grant.
5. **Independent tool updates.** [#68](https://github.com/irnbru-pm/irnbru/issues/68)
   remains scheduled for v1.0. Vault [separates update from hardening](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/docs/adr/0072-managed-tool-updates.md).
   IrnBru still compiles release pins into the app. Validate a signed
   upgrade under a fixed app build with current receipt and caller checks.
