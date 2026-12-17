# Automic Vault 5.1.0 comparison for IrnBru 1.0.0-rc.1

First pass for [#56](https://github.com/irnbru-pm/irnbru/issues/56).
[IrnBru a3a40f3d](https://github.com/irnbru-pm/irnbru/tree/a3a40f3d88041ac653fecfbe4080a3911dadd836)
is the feature snapshot before publication. Its checked-in version is 0.6.0.
[Vault d8e7bb71](https://github.com/automic-vault/automic-vault/tree/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168)
is release 5.1.0. Reconcile the published tag and component pins before sign-off.

## Findings to resolve before final release

1. **Missing destination handling for named S3-compatible profiles.**
   [Vault #477](https://github.com/automic-vault/automic-vault/commit/4c84a59)
   introduced named provider profiles with a displayed HTTPS destination.
   IrnBru's [profile parser](../../Sources/IrnBruAuthorization/AWSCredentials.swift)
   accepted both examples below and produced the same chain as a profile
   containing only the region. The [helper](../../Sources/IrnBruHelper/AWSService.swift)
   emits just the section, region and credential process. The [launcher](../../Sources/IrnBruAWS/main.swift)
   replaces the vendor config with that output. A user can therefore lose
   their intended destination without a warning. A live request and the final
   network destination were not tested. Recommend rejecting unsupported
   endpoint settings before credential use until destination binding is reviewed.
2. **Different management behavior while locked.** [Vault ADR 0087](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/docs/adr/0087-secret-management-availability.md)
   requires a fresh device-only When Unlocked read before inventory or new
   management operations. Its [policy deletion](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/src/menu-helper/Sources/MenubarHelperCore/DashboardSnapshot.swift#L2036-L2046)
   stays independent. IrnBru's [store](../../Sources/IrnBruAuthorization/VaultStore.swift)
   lists attributes and checks for an exact item before deletion. No equivalent
   availability probe was found. [New credential defaults](../../Sources/IrnBruAuthorization/KeychainDefaults.swift)
   allow use after first unlock. The [guest probe](#locked-keychain-probe)
   confirmed a difference at the storage layer. Review the user-facing
   management paths before final release. Preserve authorized background
   use and the ability to revoke policy independently of inventory.
3. **Different approval behavior.** [Vault #469](https://github.com/automic-vault/automic-vault/commit/fddf01b)
   denies the pending request before opening launcher configuration.
   [IrnBru](../../Sources/IrnBruHelper/ToolApprovals.swift) offers an explicit
   Configure and allow action. Compare requester identity and cancellation
   after the target or its policy changes, including [Vault #473](https://github.com/automic-vault/automic-vault/commit/7c12650).
   Do not infer that a user opening settings approved the original request.

The offline AWS probe passed each snippet separately to
`AWSProfileChain.parse(_:selectedProfile:)` with `fixture` selected.
No credentials were supplied. No provider was contacted.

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
Wait for the initial 5/1/0 counts, set immediate lock in the guest, then
sleep the guest display. Treat a run without the protected read refusal
as inconclusive. In the original experiment, launchctl submit retried the
finished probe while locked and the fresh setup failed with -25308.
The table uses the first complete run. Discard the guest after testing.

## Coverage and limits

The [inventory](vault-inventory-rc1.csv) expands the [earlier matrix](isotope-security-0.3.md).
It covers 30 [named hardeners](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/src/isotopes/hardeners/mod.rs#L337-L446),
40 [additional wrappers](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/src/isotopes/hardeners/env_wrapper.rs#L8162)
after deduplicating doctl and hcloud, two signing gates and all 161
[detectors](https://github.com/automic-vault/automic-vault/blob/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168/src/isotopes/detectors/mod.rs#L248-L410).
The detector names were checked against the metadata catalog. Vault 5.1
adds Scaleway detection. A matching cleanup path indicates a test candidate,
not equivalent monitoring. Missing means no matching Isotope identified.
Package installation alone does not confer credential protection.

Seven of twelve IrnBru Isotopes overlap. Five add a distinct integration
(Azure, cf, Firebase, Keyring and Vercel). The [access-level table](automic-vault-parity.md#access-levels-before-the-10-candidate)
still applies at the generic rule level. Compare actual command dispatch
separately. In particular, Fly's environment wrapper and a signed CLI have
different executable trust boundaries.

| Layer | Result | Remaining evidence |
| --- | --- | --- |
| Generic access check | All 42 decisions matched across seven levels and six operation classes. Fourteen allowed automatic use. Neither granted Unknown. | Classifiers and custom permissions can still diverge. |
| IrnBru launcher rules | 47 synthetic command cases across 12 Isotopes. All 673 combinations of those cases and valid allow/deny boundaries passed after JSON round-trip. Removing the rule restored required approval under the test default. | Exercise actual saved Keychain rules, GUI editing, alternate accounts and temporary grants in the signed builds. |
| Authorization suite | 217 tests passed in the isolated checkout. | The locked-session probe ran separately. No live cloud calls or cross-product timing comparisons in this pass. |

Reproduce with a Vault checkout containing the pinned revision and an IrnBru
checkout prepared for Swift tests.

```sh
Tests/Build/test-vault-access.sh /path/to/automic-vault
swift test --scratch-path Build/audit --disable-automatic-resolution --filter IrnBruAuthorizationTests
```

Next compare strict launcher validation on cold and warm starts against
[Vault #478](https://github.com/automic-vault/automic-vault/commit/cde71e9)
and [#479](https://github.com/automic-vault/automic-vault/commit/3459ae5).
Measure actual approval delays before adopting an optimization. The full
fork histories, sandbox and IPC checks, runtime permission comparisons,
and remaining detector dispositions are still open.
