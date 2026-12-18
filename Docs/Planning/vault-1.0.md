# Automic Vault comparison for IrnBru 1.0

**Decision on December 18, 2026.** Close [#56](https://github.com/irnbru-pm/irnbru/issues/56) at [IrnBru c89c4e02](https://github.com/irnbru-pm/irnbru/tree/c89c4e02478b2c2c7672588476162336aabcdef3). No confirmed 1.0 blocker remains untracked in this comparison. This is a source and fixture assessment. The checkout still declares 0.6.0. The final signed build needs its own validation.

**Switching from Vault.** Keep Vault protections for unsupported tools. Do not assume an installed binary inherits an existing rule, that an automatic read is equally narrow in both products, or that signing out rotates every credential. Review automatic access for each account and launcher. In particular, turn off automatic reads for gcloud if you want all requests reviewed.

## Inventory and scope

The [78-row matrix](vault-inventory-rc1.csv) now targets [Vault 5.2.0](https://github.com/automic-vault/automic-vault/tree/1a3dd907c8ee393998f8fe0176fccab8253d52a1). The [detailed 5.1.0 comparison](vault-rc1.md) preserves the original tests and source citations. The [5.2 release](https://github.com/automic-vault/automic-vault/releases/tag/5.2.0) added [Scaleway](https://github.com/automic-vault/automic-vault/blob/1a3dd907c8ee393998f8fe0176fccab8253d52a1/src/isotopes/hardeners/scw.md), with a pinned launcher, one default configuration and protected server list, get and delete operations. IrnBru has no equivalent. The [source delta](https://github.com/automic-vault/automic-vault/compare/d8e7bb718d419ec88c2e2cd77ffd781afe2d3168...1a3dd907c8ee393998f8fe0176fccab8253d52a1) leaves the generic decision table and environment wrapper registry unchanged.

| Coverage | Disposition for 1.0 |
| --- | --- |
| 31 named Vault hardeners and 40 additional wrappers | 71 distinct entries after counting doctl and hcloud once each. Seven direct counterparts, two partial workflows and **62 missing**. Missing entries are outside the 1.0 product scope. |
| Seven direct counterparts | Intentional differences detailed below. The same credential can confer much broader authority at the provider than the local rule permits a caller to request. |
| Homebrew and uv | Partial. Bru reviews its own transactions. It does not gate a separate brew installation or supply Vault’s private uv index credential workflow. |
| Five IrnBru-only Isotopes | [Azure, Cloudflare, Firebase, Vercel and Keyring](vault-rc1.md#additional-permission-checks). Cloudflare CLI is distinct from Vault’s Wrangler. Keyring reads disclose secrets and mutations require review. |
| Two signing gates | [SSH](vault-rc1.md#ssh-agent-permissions) separates Git reads, pushes and other SSH. [GPG](vault-rc1.md#gpg-signing-permissions) permits per-request denial and one automatic key per launcher. Persistent GPG denial is intentionally omitted. |

The reviewed baseline versions are starting points for the update service. They do not certify future releases. The [access table](automic-vault-parity.md#access-levels-before-the-10-candidate), [policy storage and sandbox review](vault-rc1.md#privilege-boundaries-and-policy-storage) and linked per-tool probes describe the enforcement boundaries.

| Tool | What changes for a Vault user |
| --- | --- |
| [GitHub](vault-rc1.md#github-permissions) | Read, local write, remote write and disclosure remain distinct. Standing rules are account-specific. Ambiguous requests and some API responses require stricter review. |
| [AWS](vault-rc1.md#aws-permissions) | Read, write and elevated use are profile-sensitive. Custom endpoints are rejected instead of silently falling back. Sensitive IAM and STS operations have narrower reuse. |
| [Google Cloud](vault-rc1.md#gcloud-permissions) | Vault classified these commands as Unknown. IrnBru recognizes reads, writes and disclosures. An admitted launcher can receive a recognized read under the default policy. |
| [DigitalOcean](vault-rc1.md#doctl-permissions) | Named contexts have separate policies. The worker receives the approved context’s session. |
| [Fly](vault-rc1.md#flyio-permissions) | A signed worker replaces environment injection. A shared login can span apps. |
| [Railway](railway-67.md) | Production API only. Revision 5 rejects unsupported environments and stops forwarding after failure. The [process decision test](vault-process-decisions.md#verification) reduced four identical whoami prompts to one. |
| [Supabase](vault-rc1.md#supabase-permissions) | Separate profile grants. Status can expose credentials, so it requires disclosure access. |

## Decisions after the first review

1. **Covered.** The endpoint and [stale grant fixes](vault-rc1.md#oauth-login-replacement) are on main. Verified command reuse binds an exact read or an explicit denial to a process generation for at most five minutes. This cap never times out an unanswered prompt. [Timed windows](../ADR/0057-two-minute-approval-windows.md) have separate semantics. GPG windows can follow separate verified Git invocations under the same eligible helper. An unverified intermediary stays invocation-bound.
2. **Covered with exceptions.** [#68](isotope-updates-68.md) added independent signed release discovery and protected receipt checks. The [distribution rules](../../Isotopes/README.md) retain a vendor path for AWS and exclude Railway releases known to predate the fix. The helper rechecks the active [GitHub executable](../../Sources/IrnBruHelper/GitHubService.swift) or [OAuth installation](../../Sources/IrnBruHelper/OAuthService.swift) at fulfillment. Only doctl completed the full interrupted upgrade, reboot and offline sequence.
3. **Intentionally different.** The [four optional Vault features](vault-process-decisions.md#decisions-for-10) stay out. Background availability remains a supported policy. [Locked credential tests](vault-rc1.md#intentional-difference-for-background-cli-credentials) cover context-authorized CLI changes. Credential detectors are outside scope. [#66](sign-out-66.md) separately replaced onboarding deletion with optional native sign-out.
4. **Unresolved behavior and release checks.** No claim of equivalent prompt cancellation on sleep, lock or fast user switching, or equivalent warnings after a target changes. Include those observations, same-PID replacement, live AWS and longer idle profiling in [#13](https://github.com/irnbru-pm/irnbru/issues/13). Record the actual build and package revisions in [#20](https://github.com/irnbru-pm/irnbru/issues/20). Nested launcher attribution remains [#17](https://github.com/irnbru-pm/irnbru/issues/17), remote approval [#30](https://github.com/irnbru-pm/irnbru/issues/30), repeated package work [#38](https://github.com/irnbru-pm/irnbru/issues/38) and Homebrew provenance [#39–41](https://github.com/irnbru-pm/irnbru/issues/39).

## Final replay

- The [registry check](../../Tests/Build/test-vault-inventory.py) matched all 78 rows and all 12 IrnBru baselines. The [generic comparison](../../Tests/Build/test-vault-access.sh) matched 42 decisions against each Vault release. Fourteen allow automatic use. None automatically authorize Unknown. An exact repeated request can still reuse an explicit decision.
- The six pinned Vault 5.1 classifier replays passed their expected differences. AWS covered 16,571 operation pairs and 25 additional fixtures. GitHub covered 128 fixtures, 112 built-in writes and 1,301 REST operations. The other probes covered 18 doctl, 18 Fly, 20 Railway and 22 Supabase pairs. These results do not establish live provider behavior.
- The Swift run reported 631 tests including 23 skips. 608 passed and none failed. The optional 30-panel AppKit benchmark passed separately, leaving 22 unexercised tests. These include environment-specific launcher, artifact, service and large installation checks. The pinned REST test and [saved policy boundary test](../../Tests/IrnBruAuthorizationTests/IsotopeGateBoundaryTests.swift) ran. Earlier [Tart evidence](vault-process-decisions.md#verification) distinguishes live XPC from direct helper calls. That matrix was not rerun on a final release binary.
- [Panel dispatch through close](../../Tests/IrnBruHelperTests/ApprovalBurstTests.swift) took 0.21 ms median and 16.87 ms nearest-rank p95. Thirty panels took 1.85 s overall. This excludes XPC, credential use and human response. The [read-ahead benchmark](../../Tests/Build/benchmark-vault-read-ahead.sh) on the signed #68 stage measured 10.22 ms median without the hint and 10.30 ms with it over 20 warm pairs. Keep strict checks. Neither measurement predicts cold launch time or sustained helper power use.

Run from the repository root with a Vault checkout containing both pinned commits and the [pinned API description](vault-rc1.md#offline-classifier-replay).

```sh
python3 Tests/Build/test-vault-inventory.py "$vault"
for check in access aws doctl fly github railway supabase; do
    bash "Tests/Build/test-vault-$check.sh" "$vault" "$api" || exit 1
done
IRNBRU_GITHUB_OPENAPI="$api" swift test --disable-automatic-resolution --filter 'IrnBruAuthorizationTests|IrnBruHelperTests|IrnBruInstallationTests|IrnBruAppTests'
IRNBRU_APPROVAL_BURST=1 swift test --disable-automatic-resolution --filter githubApprovalBurst
bash Tests/Build/benchmark-vault-read-ahead.sh "$vault" "$app"
```
