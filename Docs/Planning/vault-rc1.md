# Automic Vault 5.1.0 comparison for IrnBru 1.0.0-rc.1

See the [final comparison](vault-1.0.md) for Vault 5.2, the updated inventory,
release decisions and final replay. The figures below describe the earlier
Vault 5.1 snapshot. The [process decision follow-up](vault-process-decisions.md)
records the additional Tart checks.

Comparison record for [#56](https://github.com/irnbru-pm/irnbru/issues/56).
[IrnBru a3a40f3d](https://github.com/irnbru-pm/irnbru/tree/a3a40f3d88041ac653fecfbe4080a3911dadd836)
is the feature snapshot before publication. Its checked-in version is 0.6.0.
[Vault d8e7bb71](https://github.com/automic-vault/automic-vault/tree/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168)
is release 5.1.0. The fixes and probes described below are on the audit branch through
`2812de66`. Published IrnBru 0.6.0 and the local signed rehearsal are separate
artifacts. At review, main (`bfb00e6b`) differed from the starting snapshot
only in formula preparation pins. No public RC tag was available to certify.

## Release decisions

1. **Before shipping**, integrate the AWS destination check and temporary
   grant fixes below. Verify the actual signed build against this snapshot
   in [#13](https://github.com/irnbru-pm/irnbru/issues/13) and confirm shipped
   contents in [#20](https://github.com/irnbru-pm/irnbru/issues/20). Publishing
   this comparison alone does not put those changes in a release.
   [#67](https://github.com/irnbru-pm/irnbru/issues/67) tracks Railway's
   production fallback and whether repeated requests cause repeated prompts.
2. **Switching costs.** Of 70 Vault hardeners and wrappers, seven have direct
   Isotope counterparts, two have partial package workflows and 61 are missing.
   Keep existing protections for unsupported tools. Installing the binary alone
   cannot preserve the user's Vault policy. The [inventory](https://github.com/irnbru-pm/irnbru/blob/08631767/Docs/Planning/vault-inventory-rc1.csv)
   distinguishes lost gates, absent credential injection and ungated workflows.
   These integrations are outside the 1.0 feature set. SSH and GPG are counted
   separately. [#66](https://github.com/irnbru-pm/irnbru/issues/66) owns
   pre-migration sign-out. No detector parity is planned.
3. **Later work.** Nested launcher classification remains [#17](https://github.com/irnbru-pm/irnbru/issues/17).
   Remote approval remains [#30](https://github.com/irnbru-pm/irnbru/issues/30).
   Metadata authenticity, provenance and receipts remain
   [#39](https://github.com/irnbru-pm/irnbru/issues/39),
   [#40](https://github.com/irnbru-pm/irnbru/issues/40) and
   [#41](https://github.com/irnbru-pm/irnbru/issues/41).

**Vault 5.2 addendum.** The installed version adds a [Scaleway gate](https://github.com/automic-vault/automic-vault/blob/1a3dd907c8ee393998f8fe0176fccab8253d52a1/src/isotopes/hardeners/scw.md).
It supports a default account and selected server list, get and delete operations.
IrnBru lacks this integration. This extra missing gate is outside the 5.1 counts.

**Package workflows.** Vault's [deprecated Homebrew protection](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/src/isotopes/hardeners/homebrew.md)
separates read/update from write for existing installations. [Bru review](../ADR/0048-approve-resolved-bottles-before-preparation.md)
covers resolved installs and upgrades within Bru. It provides no policy over
a separate brew installation. Vault's [uv hardener](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/src/isotopes/hardeners/uv_cli.md)
has a private helper for HTTP Basic credentials. [Bru](../Integrations/uv.md)
reviews shared interpreter installations and leaves environments writable.
Do not assume index credentials receive equivalent protection.

## Findings and dispositions

1. **Custom endpoints rejected after the initial audit.**
   [Vault #477](https://github.com/automic-vault/automic-vault/commit/4c84a59)
   introduced named provider profiles with a displayed HTTPS destination.
   IrnBru's [profile parser](../../Sources/IrnBruAuthorization/AWSCredentials.swift)
   accepted both examples below and produced the same chain as a profile
   containing only the region. The [helper](../../Sources/IrnBruHelper/AWSService.swift)
   emits just the section, region and credential process. The [launcher](../../Sources/IrnBruAWS/main.swift)
   replaces the vendor config with that output. A user can therefore lose
   their intended destination without a warning. A live request and the final
   network destination were not tested. The fix in `c1a3e004` rejects
   these profiles during resolution. Custom routing remains unsupported.
2. **Different approval behavior.** [Vault #469](https://github.com/automic-vault/automic-vault/commit/fddf01b)
   denies the pending request before opening launcher configuration.
   [IrnBru](../../Sources/IrnBruHelper/ToolApprovals.swift) offers an explicit
   Save Settings and Approve action. The [Tart checks](#approval-cancellation-and-revocation-in-tart)
   support keeping this difference for GitHub. Same-PID replacement remains
   unverified in the scope of [Vault #473](https://github.com/automic-vault/automic-vault/commit/7c12650).

Before the fix, the offline AWS probe passed each snippet separately to
`AWSProfileChain.parse(_:selectedProfile:)` with `fixture` selected.
The follow-up used a synthetic access-key pair in a separate credentials
string. Both profile rows offered import and returned a nonempty import
digest. For both, `aws --profile fixture s3 ls` classified as Read Only.
The same endpoint supplied via `--endpoint-url` classified as Unknown. With
validation stubbed to allow the request, the [issuer](../../Sources/IrnBruAuthorization/AWSCredentialIssuer.swift)
called the mock STS closure once for GetSessionToken in us-east-1. The
[real signer](../../Sources/IrnBruAuthorization/AWSCredentials.swift#L163-L173)
constructs an AWS STS hostname from the region. No request was sent.
This does not establish that an S3 operation completed or a secret leaked.

The [regression tests](../../Tests/IrnBruAuthorizationTests/AWSProfilesTests.swift)
reproduced the failure and now pass alongside the full authorization suite
(220 tests). Direct endpoints and services references on the selected profile
or any source prevent import and chain construction before STS. The error
identifies the profile and setting without printing its value. Unrelated
profiles still resolve. This check covers the managed config path. It does
not add support for custom destinations or change explicit CLI flag policy.

```ini
[profile fixture]
region = us-east-1
endpoint_url = https://storage.example.invalid
```

```ini
[profile fixture]
region = us-east-1
services = fixture
[services fixture]
s3 =
  endpoint_url = https://storage.example.invalid
```

## Intentional difference for background CLI credentials

[Vault ADR 0087](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/docs/adr/0087-secret-management-availability.md)
requires a fresh When Unlocked check for inventory and management. IrnBru
brokers CLI operations. A background credential can remain available after
the screen locks, subject to its Keychain protection and the authorization
for that specific operation. Locking must never expand a grant. We deliberately
keep background storage available for authorized CLI operations. This decision
does not extend to dashboard access or changing access policies.

For GitHub, even full command access leaves saving and deleting credentials
subject to separate approval. [GateConfiguration](../../Sources/IrnBruAuthorization/GateConfiguration.swift)
requires review for both. [CredentialRequest](../../Sources/IrnBruAuthorization/RequestLedger.swift)
classifies them as unknown, which [ApprovalWindows](../../Sources/IrnBruAuthorization/ApprovalWindows.swift)
excludes. A command grant alone cannot authorize deleting the token on logout.

### GitHub grant test in Tart

The [signed fixture](../../Tests/Integration/LockedStoreProbe.swift) ran once
unlocked and again in the same disposable macOS 27.2 (26B123) guest after
the screen locked. A When Unlocked control refused reads with -25308 at
21 seconds and again after the locked checks. Both phases passed.

| Check with a synthetic GitHub account | Result in both phases |
|---|---|
| Read-only policy and a temporary read window for `pr list` | Allowed use and read the original value |
| Save or delete with the same arguments or the corresponding auth command | Separate approval required at all five levels. No window matched or opened. Stored bytes stayed identical |
| Changed gate revision before save, changed credential revision before delete | Both stale transactions failed. The old read window no longer matched the updated credential |
| Simulated once-only approvals with current revisions | Saved and read back the replacement, then deleted it and confirmed absence |

The probe uses production gate, window, transaction and Keychain code.
It supplies synthetic execution evidence and invokes the final transaction
directly for the once-only decisions. It does not exercise the helper's
IPC admission, live process revalidation, approval UI or biometric checks.
Each phase starts with a fresh account. Crossing the lock boundary during
an in-flight approval and other providers' refresh paths remain untested.

## Locked Keychain probe

On December 17, two disposable Tart clones of `golden-gate-base` ran macOS
27.2 (26B123). A Developer ID-signed [probe](../../Tests/Integration/LockedStoreProbe.swift)
compiled the actual IrnBru store with the helper's provisioning profile.
Only random synthetic accounts and local, device-only items were used.
The guest session reported a locked screen. The decisive check was a
When Unlocked data read returning `errSecInteractionNotAllowed` (-25308),
12 seconds after the second probe started. A separate After First Unlock
control remained readable. The first run used one mixed inventory and
reproduced the edit and deletion results after 16 seconds.

| Storage operation | Before locking | After the protected read failed |
| --- | --- | --- |
| List an empty service | 0 | 0 |
| List a background-only service | 1 | 1 |
| List a mixed service | 5 | Refused with -25308 |
| Read the protected control | Readable | Refused with -25308 |
| Read the background control | Readable | Readable |
| Update a background item | Fixture created | New value verified by reading it back |
| Delete another background item | Fixture created | Confirmed absent |
| Delete a When Unlocked item | Fixture created | Refused with -25308 |

Vault's documented management precondition would reject all three lists
and both kinds of mutation. Vault itself was not run. IrnBru's direct
storage calls do not exercise [IPC and app admission](../../Sources/IrnBruHelper/Server.swift)
or [authentication and revision checks](../../Sources/IrnBruHelper/ToolApprovals.swift).
These results establish no unauthorized access through the shipped app.
Still test a lock between review and fulfillment, sync conflicts, and
revocation during lock with signed clients.

Build with `bash Tests/Integration/test-keychain.sh --build-locked-store-probe`.
Copy the printed bundle into a disposable, logged-in guest. Run its
`Contents/MacOS/Probe` once in the GUI session, without automatic restart.
Wait for `unlocked grants passed`, set immediate lock in the guest, then
sleep the guest display. Treat a run without the protected read refusal
as inconclusive. In the original experiment, launchctl submit retried the
finished probe while locked and the fresh setup failed with -25308.
The table uses the first complete run. Discard the guest after testing.

## Coverage and limits

The [inventory](https://github.com/irnbru-pm/irnbru/blob/08631767/Docs/Planning/vault-inventory-rc1.csv) expands the [earlier matrix](isotope-security-0.3.md).
It covers 30 [named hardeners](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/src/isotopes/hardeners/mod.rs#L337-L446),
40 [additional wrappers](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/src/isotopes/hardeners/env_wrapper.rs#L8162)
after deduplicating doctl and hcloud, two signing gates and five IrnBru-only integrations.
Package installation alone does not confer credential protection.

Seven of twelve IrnBru Isotopes overlap. Five add a distinct integration
(Azure, cf, Firebase, Keyring and Vercel). The [access-level table](automic-vault-parity.md#access-levels-before-the-10-candidate)
still applies at the generic rule level. Compare actual command dispatch
separately. In particular, Fly's environment wrapper and a signed CLI have
different executable trust boundaries.

| Layer | Result | Remaining evidence |
| --- | --- | --- |
| Generic access check | All 42 decisions matched across seven levels and six operation classes. Fourteen allowed automatic use. Neither granted Unknown. | Classifiers and custom permissions can still diverge. |
| IrnBru launcher rules | 48 synthetic command cases across 12 Isotopes. All 693 combinations of those cases and valid allow/deny boundaries passed after JSON round-trip. Removing the rule restored required approval under the test default. | Exercise actual saved Keychain rules, GUI editing, alternate accounts and temporary grants in the signed builds. |
| Authorization suite | 222 tests passed in the isolated checkout. | The locked-session probe ran separately. No live cloud calls or cross-product timing comparisons in this pass. |

Reproduce with a Vault checkout containing the pinned revision and an IrnBru
checkout prepared for Swift tests.

```sh
Tests/Build/test-vault-access.sh /path/to/automic-vault
swift test --scratch-path Build/audit --disable-automatic-resolution --filter IrnBruAuthorizationTests
```

## Privilege boundaries and policy storage

Local rehearsal app CDHash `32541f428417b19e7879c8e0656c6c3ed145192a`
passed deep strict signature validation. Of the app, login helper, installer,
bru-prepare, bru and AWS launcher, only the login helper declared the private
Keychain group. None of those six declared App Sandbox. The [management listener](../../Sources/IrnBruHelper/Server.swift#L881-L886)
sets a signing requirement for app connections. [Preparation](../../Native/bru/src/preparation_sandbox.rs)
uses its own deny-by-default sandbox with stage-specific execution and
network allowances. These are separate controls.

Vault's [SecretProxy](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/src/menu-helper/Sources/MenubarHelper/SecretProxy.swift#L649-L668)
checks hardened runtime and the App Sandbox, network client and network
server entitlements. This evidence is specific to the proxy. It does not
establish that the main helper or every wrapper runs sandboxed.

Vault [deletes the last policy record](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/src/menu-helper/Sources/MenubarHelperCore/DashboardSnapshot.swift#L1827-L1843)
through a non-synchronizing Keychain query independent of secret inventory.
IrnBru [writes policy records](../../Sources/IrnBruHelper/ToolApprovals.swift#L870-L890)
to a separate device-local service and checks the policy revision before
fulfillment. The following tests cover GitHub revocation in IrnBru.

## Approval cancellation and revocation in Tart

The [regression probe](../../Tests/Integration/RevocationProbe.swift) passed
in a disposable macOS 27.2 (26B123) guest. It linked the testable helper
and used its Developer ID signature, provisioning profile and private Keychain
group. Only synthetic values were stored. The clean build finished with
`ALL PASSED` and launchd exit code 0. The guest was deleted.

**Intentional difference.** Opening Configure Gate keeps the original request
pending. Cancel dismisses the editor without approving or denying that request.
The user can still explicitly approve or deny it. A disconnected request
cannot be revived by saving an already open sheet. This supports the combined
Save Settings and Approve action without requiring a second CLI invocation.

### Signed CLI over XPC

The actual managed GitHub CLI v2.103.3_2 ran `gh auth token --hostname github.com`
against the [GitHub service](../../Sources/IrnBruHelper/GitHubService.swift).
The probe compared stdout in memory. No GitHub account was used.

| Pending operation | Observed result |
|---|---|
| Allow once with unchanged state | Successful exit and exactly the synthetic token |
| Terminate CLI with Configure Gate open, then click Save Settings and Approve | Request disappeared, empty stdout, policy unchanged, no grant. A second decision found no pending request |
| Change default policy to require approval before allowing the pending request | Authorization context changed. Nonzero exit and empty stdout |
| Replace credential before allowing the pending request | Credential revision check rejected approval. Nonzero exit, empty stdout and no pending request or grant |

### Direct helper controls

A suspended signed CLI supplied real process evidence for `pr list` without
executing the command. The probe used the normal queue and AppKit controls
for opening and cancelling the editor. It drove decisions and policy edits
through [ToolApprovals](../../Sources/IrnBruHelper/ToolApprovals.swift).

- A disconnected caller or process exit cancelled the request exactly once.
  Disconnecting during simulated authentication also prevented fulfillment.
- A newer policy revision prevented a stale combined save and approval.
  Changing policy during simulated authentication stopped an Allow once.
- A temporary grant authorized a repeat. Both End and a policy edit removed
  it and restored prompting. A saved read rule authorized a repeat, and
  revoking it restored prompting. Fresh gate instances loaded both changes.

This covers GitHub in an unlocked guest. The shipping login helper, physical
Touch ID, same-PID executable replacement, and other providers were not
exercised. The probe invokes decisions in process and does not automate
the management app. Vault behavior here is based on source review.

### Reproduction

Build with `bash Tests/Integration/test-keychain.sh --build-revocation-probe`.
Copy the printed app into a disposable logged-in guest with no IrnBru
installation or saved credentials. Stage the signed managed CLI at
`/opt/bru/pkg/gh/v2.103.3_2/gh` with root-owned directories (0755) and
executable (0555). In that user's GUI launchd domain bootstrap a one-shot
LaunchAgent with RunAtLoad, MachServices `dev.mxcl.irnbru.approval` and
`dev.mxcl.irnbru.scripts` both true, and ProgramArguments containing the
absolute path to `Helper.app/Contents/MacOS/Probe` and `--disposable-guest`.
Capture stdout and require the final success line and exit code above.
Discard the guest afterwards because fixture policies remain in its Keychain.

## GitHub permissions

Compared [Vault 5.1 gate definitions](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/src/menu-helper/Sources/MenubarHelperCore/DashboardSnapshot.swift#L701-L732)
and its [denial thresholds](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/src/menu-helper/Sources/MenubarHelperCore/LauncherDenial.swift#L5-L12)
with [IrnBru's editor model](../../Sources/IrnBruAuthorization/GatePolicyPresentation.swift)
and [gate](../../Sources/IrnBruAuthorization/GateConfiguration.swift).
Both start at Read Only for an eligible launcher. Each automatic level includes
the preceding ones. Users can separately choose the first level to deny.
Anything between automatic access and denial requires approval.

| Automatic access through | Newly eligible example | Still requires review without a denial rule |
|---|---|---|
| Approval Required | None | `gh pr list` |
| Read Only | `gh pr list` | `gh pr checkout 123` |
| Local Write | `gh pr checkout 123` | `gh pr merge 123` |
| Write Access | `gh pr merge 123` | `gh auth token` |
| Secret Disclosure | `gh auth token` | Unrecognized command |

**Covered.** The [signed Tart probe](../../Tests/Integration/RevocationProbe.swift)
persisted all 20 valid allow/deny boundary pairs for each of the five columns,
including Unknown. All 100 decisions matched. Each edit went through the
helper and was loaded by a fresh gate from the guest Keychain. Real signed
`gh` processes supplied argv while suspended. No checkout or merge ran.
This tests the editor model and enforcement, without dragging the UI controls.
The policy governs credential release. It does not narrow a token's GitHub
scopes or restrict a standing rule to one repository.

**Account scope differs.** Vault registers [one gh gate for GH_TOKEN_*](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/src/isotopes/hardeners/gh_cli.rs#L120-L131).
IrnBru scopes standing rules to accounts. Over live XPC a unique host-default
match used the named account's disclosure permission. Switching to another
account or matching two accounts prompted again. Denying returned no token.
Users must repeat a broad rule for each account they intend to authorize.

**Temporary access differs.** [Vault's ten-minute write grant](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/src/menu-helper/Sources/MenubarHelperCore/TemporaryAccessGrant.swift#L47-L127)
requires an eligible launcher and a recognized task, covers lower levels
and excludes disclosure. Vault also supports pausing and extending the timer.
[IrnBru](../ADR/0057-two-minute-approval-windows.md) uses a renewable
1, 2, 5 (default) or 10 minute idle interval for a single class, launcher
process and credential. Unlabeled requests can match each other. A write
window cannot authorize disclosure. A separate timed disclosure can repeat
the same command. In the VM, a second identical `gh auth token` returned the
fixture without prompting. Replacing `--hostname` with `-h` prompted again.
Ending the window restored prompting. This is intentional under ADR 0057.
Users who require a fresh decision for every disclosure while retaining
timed writes lack a separate disclosure reuse preference. No policy changed.

### Offline classifier replay

The [replay](../../Tests/Build/test-vault-github.sh) compiles Vault's pinned
[gh parser](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/src/menu-helper/Sources/MenubarHelper/main.swift#L11507-L11697)
and its GraphQL parser alongside IrnBru's classifier. Each counts fixture
rows, including duplicates, rather than distinct commands.

| Input | Same classification | Difference |
|---|---:|---|
| 128 Vault self-check rows | 119 | Nine incomplete, file-backed or ambiguous API/GraphQL requests moved from Write to Unknown |
| 112 built-in write entries | 112 | None |
| 1,301 REST operations | 1,266 | 28 disclosures and seven Unknown. With redirect redaction signalled, four log reads match again |

The stricter cases are intentional. No fixture gained automatic access.
Redirect handling was tested as classifier input only. Neither network
behavior nor Vault's running GUI was exercised. The deprecated Vault Git
HTTPS adapter and nested launcher attribution ([#17](https://github.com/irnbru-pm/irnbru/issues/17))
are outside this direct CLI comparison.

Use [the pinned REST description](https://github.com/github/rest-api-description/blob/b773c8cab42a20659b8aa3a5f26704a23e7bebb2/descriptions/api.github.com/api.github.com.json)
for both commands. The second checks exceptions by operation ID. All 220
authorization tests passed with it enabled.

```sh
Tests/Build/test-vault-github.sh /path/to/automic-vault /path/to/api.github.com.json
IRNBRU_GITHUB_OPENAPI=/path/to/api.github.com.json swift test --scratch-path Build/audit --disable-automatic-resolution --filter IrnBruAuthorizationTests
```

## AWS permissions

**Covered for direct CLI permission levels.** [Vault 5.1](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/src/menu-helper/Sources/MenubarHelperCore/DashboardSnapshot.swift#L701-L766)
and [IrnBru](../../Sources/IrnBruAuthorization/GatePolicyPresentation.swift)
offer the same cumulative levels. Both start at Read Only for an eligible
launcher. A denial threshold blocks that column and higher operations.
Users can also deny Unknown alone. The gap between automatic and denied
operations prompts for approval.

| Automatic access through | Newly allowed example | Next example still requires review |
|---|---|---|
| Approval Required | None | `aws s3 ls` |
| Read Only | `aws s3 ls` | `aws ec2 start-instances` |
| Write Access | `aws ec2 start-instances` | `aws iam list-users` |
| Elevated Secret Application | `aws iam list-users` | An unrecognized operation |

**Profile scope differs.** Vault registers [one AWS gate](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/src/isotopes/hardeners/aws_cli.rs#L275-L303).
IrnBru uses the selected profile's rules even when the credential comes
from a different profile. A deployment role can have a narrower rule than
its source. Standing approval covers an operation class. Restrictions on
specific resources still depend on the AWS permissions of the identity.
IrnBru's timed grants use the same idle interval and process rules described
for GitHub, plus the resolved AWS profile chain. Elevated approvals additionally
match executable path and arguments. Vault's temporary write grant excludes
elevated use. Unknown cannot open a window in either product.

### Direct classifier replay

Run `Tests/Build/test-vault-aws.sh /path/to/automic-vault`. This compiles
the pinned [Vault dispatch](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/src/menu-helper/Sources/MenubarHelper/main.swift#L11041-L11043),
long-lived key predicate and AWS argument parser. The read catalogs were
byte-identical. The harness supplies direct AWS arguments and compares
[IrnBru's classification](../../Sources/IrnBruAuthorization/AWSInvocation.swift)
on the union of both read catalogs and IrnBru's write, elevated and disclosure
tables. These are bare service/operation pairs. Some require additional
arguments to run. This is not an enumeration of every CLI option or AWS API.

| Vault | IrnBru | Distinct pairs |
|---|---|---:|
| Read | Read | 7,570 |
| Write | Write | 8,793 |
| Elevated | Elevated | 189 |
| Write | Elevated | 19 |

**Intentionally stricter.** Of 16,571 pairs, 16,552 matched. The other
19 include assuming a role, exporting credentials, reading secrets and
generating signed URLs. A user with Write Access needs additional approval
for these operations. The [issuer test](../../Tests/IrnBruAuthorizationTests/AWSCredentialIssuerTests.swift)
names all 19. With a synthetic static-key profile each used a mocked
GetSessionToken exchange and returned the temporary credentials. In contrast,
a direct IAM operation on an ordinary static-key profile can receive the
original keys. All 221 authorization tests passed.

Of 25 additional Vault fixtures, 15 matched the direct gate, two were
credential-free metadata, three writes became elevated and five writes
became Unknown. These counts include incomplete inputs. No tested pair
moved to a broader automatic level. Vault's separate `aws-s3` route is
outside this comparison. Custom endpoints remain unsupported as noted above.

### Signed Tart controls

The [probe](../../Tests/Integration/RevocationProbe.swift) passed all 56 cases
in macOS 27.2 (26B123). It saved each of 14 valid default allow/deny pairs
on a role profile and reloaded each from Keychain for all four columns.
The source profile retained Read Only. A timed write worked again with the
same chain. Changing only the selected profile, role ARN or configured region
required review, as did a new policy revision. This does not establish
resource or per-command `--region` isolation.

Use the disposable guest instructions above with an additional `--aws`
argument, only the scripts Mach service, and the Amazon-signed 2.43.6
vendor executable named `aws` in the agent's working directory. It stays
suspended. The signed probe verifies live process evidence and submits
synthetic credentials and resolved chains directly to the helper gate.
This excludes live provider traffic, AWS launcher XPC, interactive login,
management UI gestures and a running Vault instance. The GitHub controls
also passed again after sharing the test harness. The guest was discarded.

## OAuth login replacement

**Fixed in `fca149c4`.** Before the fix, the [signed probe](../../Tests/Integration/SessionPermissionsProbe.swift)
confirmed that a timed write grant released a replacement credential without
review on Azure, Firebase, Vercel and Cloudflare. Checking only the credential
value during a pending request missed changes between requests. The
[helper](../../Sources/IrnBruHelper/ToolApprovals.swift) now uses the same scope
for ending temporary grants after successful saves and deletes as it uses
for granting access. Standing policy remains unchanged.

| Guest argument | Suspended write fixture | Grants retired |
| --- | --- | --- |
| `--az` | `account set --subscription fixture` | Shared AzureCloud cache |
| `--firebase` | `deploy --only hosting` | Shared Firebase record |
| `--vercel` | `deploy` | Selected global config directory only |
| `--cf` | `zones delete --zone <fixture>` | Selected Cloudflare profile only |

On macOS 27.2 (26B123) all four prompted on the first matching write
after login replacement. Removal ended the new grant. Denied changes
preserved the previous credential and grants. Simultaneous Vercel and
Cloudflare grants for a second profile remained usable. The shared Azure
and Firebase caches have no independent per-account grant to preserve.

Use the AWS guest setup with the argument above and the matching complete
bundle in the working directory (Az.app, Firebase.app, Vercel.app or Cf.app).
Archive hashes and launcher CDHashes matched the release pins. Deep strict
signature verification passed. These checks exercised the helper with signed
suspended processes, supplied contexts and synthetic Keychain callbacks.
They exclude live accounts, worker IPC and GUI interaction.

## Additional permission checks

On a fresh macOS 27.2 (26B123) Tart guest, the [probe](../../Tests/Integration/RevocationProbe.swift)
exercised the [editor model](../../Sources/IrnBruAuthorization/GatePolicyPresentation.swift),
saved and reloaded each rule and submitted requests using signed suspended
processes. Each cloud row passed all 14 valid allow/deny combinations for
each of four operations. Unknown never ran automatically. All four grant
replacement tests above passed again.

| Tool | Read | Write | Disclosure | Unknown |
|---|---|---|---|---|
| Azure | group list | account set | account get-access-token | future |
| Firebase | projects:list | deploy | functions:secrets:access | future |
| Vercel | list | deploy | env pull | future |
| Cloudflare | zones list | zones delete | accounts tokens create | future |

Use the same setup with Keyring.app and `--keyring`. Keyring starts with
no automatic access. Five saved policies across get, set and del passed
15 decisions. A get can disclose the secret. Set and del always prompt
under [the mutation rule](../../Sources/IrnBruAuthorization/GateConfiguration.swift)
even when reads are denied. Callbacks were synthetic. This checks the
decision before execution, without committing a real credential mutation.
All five bundles passed deep strict verification. The separate local test
run passed 223 authorization and 90 helper tests, plus 12 selected package tests.

## gcloud permissions

**Intentionally different.** Both products start at Read Only and offer
write, disclosure and denial thresholds. Vault 5.1's [dispatcher](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/src/menu-helper/Sources/MenubarHelper/main.swift#L10993-L11004)
returns Unknown for gcloud. None of its [ordinary allow levels](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/src/menu-helper/Sources/MenubarHelperCore/DashboardSnapshot.swift#L479-L494)
automatically grants Unknown. IrnBru [recognizes reviewed commands](../../Sources/IrnBruAuthorization/CloudCommandPolicy.swift#L234-L253).
An admitted launcher can therefore read automatically by default. To review
even recognized reads, set automatic access to none. Denying only Unknown
in IrnBru blocks fewer commands than the same setting in Vault.

Both [Vault](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/src/menu-helper/Sources/MenubarHelperCore/GcloudCredential.swift)
and [IrnBru](../../Sources/IrnBruAuthorization/GcloudContext.swift) restrict stored
credentials to Google user OAuth with approved endpoints. Vault accepts up to
1 MiB and requires Global Values. IrnBru limits the record to 64 KiB in its
private Keychain service. Its [adapter](../../Sources/IrnBruHelper/OAuthService.swift)
checks the previous value before mutation and rechecks the record and active
installation before release. Oversized records remain a compatibility limit.

### Tart results

The [signed helper probe](../../Tests/Integration/RevocationProbe.swift) passed
all 56 saved-policy cases on macOS 27.2 (26B123). It wrote each of 14 legal
allow/deny combinations and reloaded the account rule in a fresh gate for
each command. It checked automatic fulfillment, pending review or denial.

| Fixture | Class |
| --- | --- |
| `projects list` | Read |
| `services enable fixture` | Write |
| `secrets versions access latest --secret fixture` | Disclosure |
| `run services describe fixture` | Unknown |

A timed write repeated without review. Changing just the account, project
or billing project restored review. Ending the grant also restored review.
A saved write rule followed the account across both destination changes.
A different account still prompted. Denying save and delete left both
synthetic callbacks untouched. Keep saved rules at Read Only when writes
need separate project review.

Use the AWS guest setup with `--gcloud` instead of `--aws` and extract the
[pinned archive](https://github.com/irnbru-pm/gcloud/releases/tag/v592.0.0-irnbru.4)
under the working directory. Use the complete `Gcloud.app` bundle. The
executable CDHash matched `eec6ea3992940294411f72710f2f1b24a558dd0f`.
The probe inspected suspended signed processes and submitted resolved
contexts directly to the gate with synthetic OAuth callbacks. This verifies
helper decisions. It excludes SDK dispatch, adapter XPC, Google traffic,
other launcher identities, GUI editing and a running Vault instance.

### Login replacement and removal in gcloud and doctl

The [session probe](../../Tests/Integration/SessionPermissionsProbe.swift)
reproduced a stale approval on both providers. Under a Read Only standing
rule it opened two independent timed write grants. Replacing the first
credential kept the same account or context key. The next simulated
`gcloud services enable fixture` or `doctl compute droplet delete 123`
reached the credential callback without a new review.

The [helper](../../Sources/IrnBruHelper/ToolApprovals.swift) now retires the
affected account or context's temporary grants after a successful save or
delete. The probe checked that a replacement restored review, removal
left only the second grant active and denied changes preserved the original
credential and both grants. It reused the signed guest setups described
here with two synthetic Keychain records per provider. The targets stayed
suspended throughout. The probe exercised helper decisions and Keychain
callbacks without executing cloud operations or contacting providers.

## doctl permissions

See the [two-context login replacement regression](#login-replacement-and-removal-in-gcloud-and-doctl)
for the temporary grant fix shared with gcloud.

**Intentionally different.** [Vault 5.1](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/src/isotopes/hardeners/doctl.md)
applies a personal token to its signed 1.175.0 target in the default context.
[IrnBru's signed 2.9.0 bundle](../Isotopes/azure-and-digitalocean.md) brokers
sessions for named contexts, including OAuth refresh tokens. The helper
uses a separate Keychain service and a policy per context. A worker with
an approved read receives the session for that context. The policy governs
release to the CLI and does not narrow the token's provider permissions.
[Saving and deleting](../../Sources/IrnBruHelper/OAuthService.swift) require
review even with automatic disclosure. Denying a rotated refresh token save
can force a new login.

### Command comparison

Run `bash Tests/Build/test-vault-doctl.sh /path/to/automic-vault` to replay
[18 classifier pairs](../../Tests/Build/test-vault-doctl.sh). Both start at
Read Only and offer write and disclosure levels plus denial thresholds.
Vault strips its required endpoint and trace flags before matching command
prefixes. IrnBru checks [complete arguments](../../Sources/IrnBruAuthorization/CloudCommandPolicy.swift#L126-L142).

- Nine pairs matched, including droplet list and delete, token disclosure
  and Unknown for droplet SSH.
- Six were Unknown in Vault. IrnBru treats project listing and the droplet
  list alias as reads, cluster upgrade as a write, and database connections,
  registry configuration and kubeconfig output as disclosure. These can
  run automatically at the corresponding threshold.
- Three were Unknown in IrnBru. Vault classified a nonstandard format as a
  read and tagged creation and forced deletion as writes. These forms need
  review in IrnBru unless denied. The comparison covers classifier output
  only. It does not establish CLI acceptance or token delivery.

### Tart results

The [signed probe](../../Tests/Integration/RevocationProbe.swift) passed 56
saved-policy cases on macOS 27.2 (26B123). It reloaded each of 14 legal
allow and deny combinations for `compute droplet list`, `compute droplet
delete 123`, `auth token` and `compute droplet ssh 123`. Each allowed,
prompted or denied as expected. A timed write repeated for `work` and
prompted for `personal` with identical arguments. Ending it restored
review. Saved disclosure access on `work` allowed the write there only.
Denying credential save and delete left both callbacks untouched. Returning
to Read Only restored write review.

Use the AWS guest setup with `--doctl` and the complete [pinned Doctl.app](https://github.com/irnbru-pm/doctl/releases/tag/v2.9.0-irnbru.4)
under the working directory. Deep strict verification passed and the launcher
CDHash matched `00dd9f19701786cb6b7156e588adee1d5b0b3555`. Signed processes
stayed suspended. The probe supplied synthetic contexts and callbacks to the
helper directly. Worker dispatch, adapter XPC, token rotation, other launchers,
UI editing, live Vault and DigitalOcean traffic were outside this run.

## Fly.io permissions

**Fixed in `f95aed30`.** A timed deploy approval survived replacement of
the Fly login in Tart. The helper checked each pending request against
the current session but matched subsequent requests on the same
`FLY_ACCESS_TOKEN` key without a revision. [The helper](../../Sources/IrnBruHelper/ToolApprovals.swift)
now ends temporary Fly approvals on successful saves (including refresh)
and deletion. Denied changes leave existing grants intact. Saved launcher
rules persist. See the [cross-provider regression](#oauth-login-replacement) for the other OAuth integrations.

[Vault 5.1](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/src/isotopes/hardeners/env_wrapper.rs#L8189-L8195)
wraps both CLI names and supplies the token through the environment.
IrnBru uses a signed launcher and [worker](https://github.com/irnbru-pm/flyctl/blob/a574349ef14ceeb64471bf8d1bc5fc0c4dc42d70/internal/irnbru/store.go)
with one Keychain login. Caller-supplied tokens can skip that session.
[Legacy app entries](../../Sources/IrnBruAuthorization/FlyContext.swift)
support removal only. Both products start at Read Only. IrnBru's saved
rules and timed writes can span apps. The account token retains its Fly
permissions. An implicit app in a project file has no separate boundary.

### Verification

- Run `bash Tests/Build/test-vault-fly.sh /path/to/automic-vault`.
  [18 classifier pairs](../../Tests/Build/test-vault-fly.sh) passed.
  Eleven agreed. IrnBru recognizes two additional reads, machine stop as a
  write and deploy-token creation as disclosure. Vault returns Unknown for
  those four. IrnBru returns Unknown for two unreviewed flag combinations
  and a mismatched resolved deploy command.
- The [signed probe](../../Tests/Integration/SessionPermissionsProbe.swift)
  passed 56 saved-rule cases on macOS 27.2 (26B123). Fourteen settings
  were reloaded for each of status, deploy, auth token and logs. A timed
  deploy to `alpha` covered `beta` from the same launcher. Token disclosure
  and Unknown still prompted. Ending the grant restored review. Repeating
  `tokens create deploy -a alpha` reused disclosure approval but changing
  the argument to `beta` prompted. The replacement regression failed before
  the fix and passed afterward alongside logout and denial controls.
- Use the AWS guest setup with `--fly` and extract the complete
  [pinned Fly.app](../../Isotopes/fly/release.json) into the working directory.
  Archive SHA-256 and launcher CDHash matched. Deep strict signature checks
  passed. The signed processes stayed suspended. The probe supplied resolved
  commands and synthetic Keychain callbacks directly to the gate.
  Separately, `go test -tags irnbru -count=1 ./internal/irnbru` passed at the
  pinned fork revision with a socket fixture for login, denied rotation,
  deletion and malformed replies. No live Fly traffic, full adapter XPC,
  GUI interaction, alternate launcher or running Vault was tested.

## Railway permissions

**Fixed in `2b95205f`.** Replacing the synthetic login left a timed write
grant usable for `service restart` under the new login. Railway uses one
`default` record without a revision in the approval window. The helper now
ends Railway windows after successful saves (including refresh) and deletes.
Denied mutations leave the original grant intact. Saved launcher rules persist.

[Vault 5.1](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/src/isotopes/hardeners/railway.md)
migrates credentials separately for three API hosts. IrnBru's
[launcher](https://github.com/irnbru-pm/railway-cli/blob/c639b07fc339fb16e6e1c7b583610f57b288473b/isotope/launcher.mm#L58-L63)
forwards explicit Railway tokens but omits `RAILWAY_ENV`, so the
[worker](https://github.com/irnbru-pm/railway-cli/blob/c639b07fc339fb16e6e1c7b583610f57b288473b/src/config.rs#L385-L403)
selects the production API. Users relying on staging or dev API hosts
lose that selection. This is separate from deployment environments within
a project. IrnBru requires a fresh login.

### Verification

- Run `bash Tests/Build/test-vault-railway.sh /path/to/automic-vault`.
  [Twenty classifier pairs](../../Tests/Build/test-vault-railway.sh) passed.
  Fourteen agreed, including Write for service status and volume list and
  Disclosure for run, shell and local. IrnBru identifies two more variable
  disclosures and a deployment list read. SSH, connect and the tested logs
  flag require review or denial in IrnBru. This compares classification only.
- The [signed helper probe](../../Tests/Integration/SessionPermissionsProbe.swift)
  passed 56 persisted cases (14 settings across status, service restart,
  variables list and Unknown). A timed service status approval covered
  changes to either project or environment. Disclosure and Unknown still
  prompted. Ending the grant restored review. Repeating `run --environment
  dev env` reused disclosure approval. Changing the explicit environment or
  child command prompted. Replacement failed the pre-fix check and passed
  afterward alongside logout and denial controls. Fly passed again too.
- Use the AWS guest setup with `--railway` and the complete [pinned bundle](../../Isotopes/railway/release.json)
  in the working directory. On macOS 27.2 (26B123) the archive hash, deep
  strict signature and launcher CDHash checked out. Launchers stayed suspended.
  The probe used direct helper calls with synthetic Keychain callbacks.
- **[Follow-up #67](https://github.com/irnbru-pm/irnbru/issues/67).** The [signed worker test](../../Tests/Integration/test-railway-denial.py)
  returned denial for every request. Each of status, service restart,
  variables list and run env requested the default credential three times
  before exiting unsuccessfully. Check whether this repeats prompts in the
  installed app. Run in the guest with Railway.app present using
  `sandbox-exec -p '(version 1)(allow default)(deny network-outbound)' /usr/bin/python3 test-railway-denial.py --disposable-guest`.
  This used a socket fixture. Full launcher XPC, GUI prompts, live Railway
  traffic and a running Vault were outside this pass.

## Supabase permissions

**Fixed in `3f965ea0`.** A timed function deployment grant survived token
replacement under the same profile. The [helper](../../Sources/IrnBruHelper/ToolApprovals.swift)
now ends that profile’s temporary grants after a successful save or delete.
Denial leaves the grant intact. Other profiles keep their grants. Standing
rules remain in effect.

[Vault](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/src/isotopes/hardeners/supabase.md)
migrates older CLI tokens. IrnBru stores a Management API token per profile
in a private Keychain service. The [worker](https://github.com/irnbru-pm/supabase-cli/blob/a87f6d310372a2fd8921d945fc2d8fbef7834089/apps/cli/src/auth/command-credentials.layer.ts#L186-L225)
requires the production API for managed tokens. Explicit environment tokens
and project database passwords have separate handling. Both products expose
read, write and disclosure thresholds with Read Only as the initial level.

### Evidence

- Run `bash Tests/Build/test-vault-supabase.sh /path/to/automic-vault`.
  [22 classifier pairs](../../Tests/Build/test-vault-supabase.sh) passed.
  Eleven matched. IrnBru treats two status forms as disclosure because local
  status can include credentials. Vault classified them as reads. IrnBru
  recognizes two API-key disclosures, two reads and two writes that Vault
  left Unknown. The explicit YAML profile, unrecognized inspect operation
  and linked reset fixtures require review or denial in IrnBru.
- The [Tart probe](../../Tests/Integration/SessionPermissionsProbe.swift)
  passed all 56 saved-rule cases on macOS 27.2 (26B123). Fourteen settings
  were reloaded for project listing, function deployment, API keys and
  Unknown. A timed deploy covered another project within the same profile.
  Changing the project argument for API keys prompted. Grants stayed within
  the selected profile. Explicit revocation restored review. The replacement
  case failed before the fix and passed afterward alongside logout, denial
  and simultaneous grants for two profiles. Fly, Railway and doctl passed
  again. Use the AWS guest setup with `--supabase` and the complete
  [pinned Supabase.app](../../Isotopes/supabase/release.json) in the working
  directory. Archive SHA-256 and launcher CDHash matched. Deep strict
  verification passed. Suspended launchers provided process evidence. The
  probe supplied resolved profiles and synthetic Keychain callbacks directly.
- The [signed worker fixture](../../Tests/Integration/test-supabase-denial.py)
  saw one request each for project listing under the default and named
  profiles, function listing and API-key lookup. Each exited on denial.
  A custom API host failed before any token request. Run in the guest with
  `sandbox-exec -p '(version 1)(allow default)(deny network-outbound)' /usr/bin/python3 test-supabase-denial.py --disposable-guest`.
  This used a test socket. Live API calls, full launcher XPC, GUI interactions,
  other launcher identities and a running Vault were outside this pass.

## SSH agent permissions

[Vault 5.1](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/src/menu-helper/Sources/MenubarHelperCore/DashboardSnapshot.swift#L701-L760)
and IrnBru default to review for a new key. Vault's
[per-key gate](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/src/menu-helper/Sources/MenubarHelperCore/SSHAgent.swift#L10-L18)
treats [signing as one authentication class](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/src/menu-helper/Sources/MenubarHelper/main.swift#L10997).
IrnBru maps this to three cumulative [permissions](../../Sources/IrnBruAuthorization/GateConfiguration.swift)
for each key. The verified launcher can have its own rule or inherit the
default. A denial threshold takes precedence. No SSH Unknown column exists.

| Vault choice | IrnBru equivalent | Effect |
|---|---|---|
| Approval Required | Approval Required | Ask before signing |
| Allow Authentication | Allow through Other SSH | Includes Git reads, pushes and ordinary SSH |
| Deny authentication | Deny from Git reads | Blocks all three |
| No separate Git boundary | Allow through Git reads | Review pushes and ordinary SSH |
| No separate Git boundary | Allow through Git pushes | Review ordinary SSH |

**Covered with additional granularity.** The [rule tests](../../Tests/IrnBruAuthorizationTests/GitSSHTests.swift)
round-tripped all ten valid boundary pairs across upload-pack, upload-archive,
receive-pack and ordinary authentication (40 decisions). A standing permission
can span repositories. The Git-specific levels require a verified Git parent
and the [managed transport](../../Sources/IrnBruAuthorization/GitSSH.swift).
A custom Git SSH command prompted for one-time review even under Other SSH.
[Script permissions](../Integrations/blessed-scripts.md) can cover Git reads
or writes, all SSH keys or one key. Explicit key denials still apply.

**Intentional difference in reuse.** Vault [excludes SSH from decision reuse](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/src/menu-helper/Sources/MenubarHelper/main.swift#L16927-L16937).
IrnBru supports temporary approvals. A Git window binds the key, launcher,
task when present, destination and repository. A timed push supersedes
a matching read window. Ending it revokes both. Ordinary SSH has its own
window that can authorize other commands and destinations using the same
key, launcher and task. Choose Allow once for a single connection. No
rule disconnects an already authenticated connection.

### Live SSH fixture

The [signed probe](../../Tests/Integration/SSHPermissionsProbe.swift) used
Apple Git 2.54.0 (Apple Git-157), OpenSSH, a signed IrnBruSSHKey processor,
two disposable Ed25519 keys and two bare repositories in macOS 27.2 (26B123).
Only the guest loopback interface was used for the server. Each case required
both the expected client status and a new matching helper history outcome.
A preliminary run encountered server throttling after intentional denials.
The final probe spaces out failed authentications and never treats a transport
failure alone as evidence of denial.

All 30 client operations in the final run matched their expected outcome.
The probe exited 0. The client HEAD, pushed branch and FETCH_HEAD matched.

| Live case | Observed |
|---|---|
| New key, then standing Git read permission | First connection prompted. Listing refs then succeeded automatically. An explicit push denial blocked the push |
| Git pushes, then Other SSH | Push and read succeeded. Ordinary SSH prompted until Other SSH was allowed |
| Same launcher, second key | Prompted independently |
| Read window | Listing refs and fetching reused it. Archive prompted separately. Another repository, push and ordinary SSH all prompted |
| Push window | Replaced both read windows. Read, archive and push all succeeded without a prompt |
| End push window | Listing refs, archive and push each prompted again |
| Timed ordinary SSH | A different command reused the approval. Managed Git still prompted. A policy edit restored the SSH prompt |
| Explicit deny all | Listing refs failed without prompting, with a new denial in history |

The probe used the real agent socket and signed key processor. It selected
decisions in the test helper and seeded generated keys directly in its
guest Keychain. It did not test the shipping app's enrollment UI, physical
Touch ID, live forwarding, file-backed keys or Vault's running agent.
All 222 authorization tests passed. The VM was deleted.

#### Reproducing the SSH checks

Use a fresh disposable guest only. The fixture enables the SSH agent and
changes the guest's Git and SSH routing. It expects an empty IrnBru
configuration, no enrolled keys and an empty working directory owned by
the logged-in `admin` user. Use the signed processor from the candidate.

```sh
IRNBRU_SSH_PROCESSOR="$helper/Contents/MacOS/IrnBruSSHKey" \
  bash Tests/Integration/test-keychain.sh --build-revocation-probe
```

Copy the printed app into the guest. In the guest's fixture directory,
initialize bare `alpha.git` and `beta.git` repositories and a `client`
repository with one commit. Generate a guest-only Ed25519 server host
key. Pin its public key as a separate `[127.0.0.1]:32222` line in the
guest user's known_hosts. Start a separate sshd with these settings,
replacing `DIR` with the absolute fixture directory. Leave the normal
guest SSH service alone.

```text
ListenAddress 127.0.0.1
Port 32222
HostKey DIR/host
PidFile DIR/server.pid
AuthorizedKeysFile DIR/authorized
AllowUsers admin
AuthenticationMethods publickey
PasswordAuthentication no
KbdInteractiveAuthentication no
DisableForwarding yes
PermitTTY no
UsePAM yes
```

Use the GUI LaunchAgent instructions above with WorkingDirectory set to
the fixture directory, only the scripts Mach service and an extra `--ssh`
argument after `--disposable-guest`. The probe creates and rotates its own
authorized public key. Discard the entire guest when finished.

## GPG signing permissions

**Decision for 1.0.** Keep denial per request. Vault 5.1 has a
[saved signing policy](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/src/menu-helper/Sources/MenubarHelperCore/DashboardSnapshot.swift#L701-L781)
and [treats signing as a local write](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/src/menu-helper/Sources/MenubarHelper/main.swift#L10997-L11003).
IrnBru prompts by default and allows one automatic signing key per launcher.
The helper rejects generic GPG gate edits. A saved “Always Deny” rule is
intentionally out of scope. A timed approval can sign different content with
the approved key until the grant ends.

### Disposable guest results

On macOS 27.2 (26B123), the [signed probe](../../Tests/Integration/GPGPermissionsProbe.swift)
ran the helper's GPG service over XPC with the staged RC.1 signed `bru-gpg`
and `IrnBruGPGKey`. It generated two synthetic keys in the guest. The final
run passed 15 direct adapter cases and one Git commit.

- Denial returned no signature. Allow Once used key 1. Switching to key 2
  invalidated the old approval ID. An explicit full fingerprint fixed the
  selection. An unknown fingerprint and a relocated adapter failed.
- Assigning key 2 signed both an implicit request and a real Apple Git
  `commit -S` without prompting. Explicitly requesting key 1 still prompted.
- Clearing the assignment restored review. Editing key settings during
  review invalidated the pending approval and produced no signature.
- A timed approval for key 1 covered a new payload. Key 2 still prompted.
  Ending the grant restored prompting for key 1.
- Deleting the reassigned key 2 blocked its fingerprint. An implicit request
  prompted and signed with key 1 only after approval.

All eight refused operations exited unsuccessfully with empty signature output.
The [independent verifier](../../Tests/Integration/verify-gpg-permissions.mjs)
checked seven detached signatures and the reconstructed Git commit with
OpenPGP.js 6.3.3. Each passed with its expected key and failed with the other
key or modified content. Private keys stayed in the disposable guests.

### Reproduction and limits

Build with `IRNBRU_GPG_PROCESSOR="$helper/Contents/MacOS/IrnBruGPGKey" bash Tests/Integration/test-keychain.sh --build-revocation-probe`
where `helper` points to the staged helper app. In a clean guest, place the
signed adapter at `IrnBru.app/Contents/MacOS/bru-gpg` under the working
directory, copy it to `outside` and run `git init client`. Launch the probe as
a GUI LaunchAgent with that working directory, `--disposable-guest --gpg`
and Mach services `dev.mxcl.irnbru.gpg` and `dev.mxcl.irnbru.scripts`.
Run `git -C client cat-file commit HEAD > results/commit`. Copy only the
public results (commit, .asc, .data and .sig files) to a scratch directory
with the verifier and openpgp@6.3.3. Run `node verify-gpg-permissions.mjs`.

The probe used helper APIs for decisions and wrote launcher settings directly.
Coverage excludes the full app UI, physical Touch ID, Blessed Scripts, encrypted
key import, signed tags and GnuPG verification. Vault comparison was by source.

## Launcher validation timing

[Vault #478](https://github.com/automic-vault/automic-vault/commit/cde71e9)
adds a bounded filesystem read-ahead hint. The [microbenchmark](../../Tests/Build/benchmark-vault-read-ahead.sh)
ran the pinned strict resource validator with and without that hint on
macOS 27.2.1 (26B131). A fresh static code object was created for each
measurement. Each row discards two warm-up pairs, then alternates order
for 20 pairs. All checks succeeded with targeted validation available.

| Executable | Bytes | Median ms without / with | p95 ms without / with |
| --- | ---: | ---: | ---: |
| Codex CLI, run 1 | 293918848 | 136.14 / 138.08 | 138.03 / 141.71 |
| Codex CLI, run 2 | 293918848 | 137.19 / 138.26 | 147.47 / 147.46 |
| Finder | 26274368 | 11.01 / 11.08 | 11.34 / 11.28 |

Codex CLI CDHash was `1494a2ca3d55fa48edfd1dae327dd9be3762ecd9`.
There was no repeatable warm median benefit here. Both variants shared
the same filesystem cache. These results cannot rule out a cold-start
benefit or establish end-to-end approval latency. Keep the existing strict
checks. Compare cold launches and the separate metadata change from
[Vault #479](https://github.com/automic-vault/automic-vault/commit/3459ae5)
before considering a port.

## Fork history and startup checks

Compared the pinned upstream and source trees from the [release manifests](../../Isotopes)
and inspected available commit subjects. GitHub has a connected 27-commit
range including provider errors, repository discovery, refreshable credential
custody and the removal of the approval deadline. For the following forks
the local history did not establish ancestry. The tree comparisons are
complete at the two pins but the visible patch counts are lower bounds.

| Fork | Upstream | IrnBru | Visible commits | Files changed |
|---|---|---|---:|---:|
| Azure | 51552fd | 85f2350 | 5 | 11 |
| Cloudflare | ff9c6ec | 2119393 | 9 | 14 |
| doctl | 22e6684 | e3ea01d | 4 | 10 |
| Firebase | 51eb7a7 | b758a13 | 4 | 7 |
| Fly | fd05051 | a574349 | 7 | 19 |
| Keyring | 38c0401 | 5f9086d | 4 | 8 |
| Railway | f3aa334 | c639b07 | 4 | 6 |
| Supabase | ac6b3b6 | a87f6d3 | 4 | 7 |
| Vercel | 6331571 | b9e645c | 4 | 7 |

Recurring changes move bundle validation to installation and caller checks
to the helper, and authenticate helper replies using XPC requirements.
Dispatch tests changed in Azure, Keyring and doctl, flow and packaging tests
in Cloudflare, and storage tests in Fly. This inventory does not certify all
upstream releases or all fork tests. The gcloud checkout exposed one packaging
commit at 2d6a32e. AWS uses a [vendor manifest](../../Isotopes/aws/manifest.json)
and a bundled launcher. Neither supplied a comparable fork range.

On the disposable guest above, four sequential invocations per signed bundle
ran under `/usr/bin/time -l sandbox-exec -p '(version 1)(allow default)(deny network-outbound)' <launcher> --help`.
All 20 exited successfully. The first sample follows installation, signing
checks and policy tests, so caches may already be warm.

| CLI | First seconds | Median of next three seconds | Largest reported RSS, MiB |
|---|---:|---:|---:|
| Azure | 0.93 | 0.60 | 74 |
| Cloudflare | 0.49 | 0.26 | 165 |
| Firebase | 0.84 | 0.62 | 174 |
| Vercel | 0.42 | 0.24 | 127 |
| Keyring | 0.30 | 0.30 | 43 |

These are process measurements including sandbox launch overhead. They
exclude aggregate child memory, idle helper CPU and interactive approval
latency. No equivalent Vault hardener exists for these five tools. No
relative speed claim follows. Repeat on the signed build under
[#13](https://github.com/irnbru-pm/irnbru/issues/13) if a regression is seen.
Repeated package preparation is tracked in [#38](https://github.com/irnbru-pm/irnbru/issues/38).
