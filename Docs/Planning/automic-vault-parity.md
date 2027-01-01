# Automic Vault compatibility audit

See the [1.0 comparison and dispositions](vault-1.0.md) for the current inventory.

IrnBru’s credential classifiers are tested against command fixtures from Automic Vault 4.25.3 (`b5c492d6`). The publish script’s three GitHub release lookups qualify as reads.

## Access levels before the 1.0 candidate

This source comparison starts [#56](https://github.com/irnbru-pm/irnbru/issues/56).
It uses Automic Vault 5.0.0 at `988aa3a3` and IrnBru at `bc64d0f2`.
Compare [Vault’s available levels](https://github.com/automic-vault/automic-vault/blob/988aa3a3f9dfd77bcc4fdfb8ff9b453192a4fa04/src/menu-helper/Sources/MenubarHelperCore/DashboardSnapshot.swift#L700-L735)
and [authorization logic](https://github.com/automic-vault/automic-vault/blob/988aa3a3f9dfd77bcc4fdfb8ff9b453192a4fa04/src/menu-helper/Sources/MenubarHelperCore/DashboardSnapshot.swift#L479-L494)
with [IrnBru’s controls](../../Sources/IrnBruAuthorization/GatePolicyPresentation.swift),
[access checks](../../Sources/IrnBruAuthorization/PolicyTypes.swift) and
[signing rules](../../Sources/IrnBruAuthorization/GateConfiguration.swift).

| Gate | Vault | IrnBru | What to verify on the candidate |
| --- | --- | --- | --- |
| GitHub | Read, local write, write, disclosure | Same four levels | Allow a cached GET without allowing a remote write. Allow a remote write without exposing a token. |
| Cloud credentials | Standard keyed gates offer read, write and disclosure | AWS, Azure, doctl, Vercel, Firebase, Supabase, Railway, Fly, Cloudflare and gcloud expose three levels | Check each counterpart separately. For AWS include elevated secret use even when no secret is printed. |
| SSH agent | Approve, allow or deny signing | Git reads, Git pushes and other SSH have separate boundaries | Verify that a Git read grant cannot authorize a push or an unrelated SSH connection. |
| GPG signing | Approve, allow or deny | Prompt, timed approval or automatic signing with one assigned key per launcher | [Tart results](vault-rc1.md#gpg-signing-permissions). Persistent denial is intentionally outside 1.0. |
| Homebrew | Read and update is distinct from write | Package review follows the installer path | Check whether metadata refresh can be granted independently of installs and upgrades. |
| Docker | Includes local write | No corresponding Docker gate in the IrnBru control list | Record as a missing integration and assess the cost of switching. |

Both generic access checks exclude unknown operations even at the highest
level. Check denial separately from a prompt. For each Isotope, save and
reload each boundary, then exercise allowed and adjacent disallowed actions
with synthetic credentials. Repeat after revocation and with a different
launcher and account. Record the saved rule, effective decision, evidence
and any broader grant required to reproduce Vault’s behavior. This table
does not establish runtime parity or replace the complete per-Isotope review.

## GitHub direct API handling

| Request | IrnBru classification |
| --- | --- |
| `gh api --method=GET -f per_page=1 search/issues` | Read Only |
| A GraphQL pull-request query with variables and `--hostname github.com` after the subcommand | Read Only |
| `gh api -X POST repos/OWNER/REPO/dispatches` | Write Access |
| A reviewed GET with the standard Accept or API-version header written as `--header=…` | Read Only |
| A reviewed GET with `--cache 1h` | Local Write, because gh can persist the response |
| A GraphQL query supplied as `-F query=@-` | Unknown with an explanation of the standard-input boundary and guidance for non-sensitive inline queries |

The public GitHub hostname is recognized in both option positions. Explicit custom hostnames on direct API calls go to review in either position. Enterprise-host parity would need a check against the authenticated host for the selected credential. [IrnBru parser](../../Sources/IrnBruAuthorization/GitHubPolicy.swift) · [Regression tests](../../Tests/IrnBruAuthorizationTests/GitHubPolicyTests.swift)

### Portal Menu Helper requests

[Vault at db6b84f0](https://github.com/automic-vault/automic-vault/blob/db6b84f06c3492cac84074b56dc768d6507ae7df/src/menu-helper/Sources/MenubarHelper/main.swift#L11571-L11716) skips header values when identifying reads and treats remaining API calls as writes. IrnBru recognizes GitHub’s JSON, diff and patch media types explicitly. Portal’s `gh api repos/OWNER/REPO/pulls/42 -H "Accept: application/vnd.github.diff"` qualifies as Read Only. Other custom headers still trigger Unknown.

Portal also submits POST and PUT bodies with `--input -`. Vault assigns Write Access. IrnBru keeps these Unknown because the helper cannot inspect standard input.

### December 15 comparison with Automic Vault 5.0.0

The [AV dispatcher and parser](https://github.com/automic-vault/automic-vault/blob/988aa3a3f9dfd77bcc4fdfb8ff9b453192a4fa04/src/menu-helper/Sources/MenubarHelper/main.swift#L11480-L11630) still use method inference. The original fixtures passed even with a route allowlist because they contained only a few REST endpoints. IrnBru now applies the method default to unfamiliar relative routes, including filtered URLs. Fields imply POST unless the caller selects a method. Parsed GraphQL mutations take Write Access regardless of field name.

An offline comparison ran both classifiers on all 112 built-in write table entries and 1,301 operations in [GitHub’s REST description](https://github.com/github/rest-api-description/blob/b773c8cab42a20659b8aa3a5f26704a23e7bebb2/descriptions/api.github.com/api.github.com.json). Each REST case used an explicit method, numeric sample path parameters and `--include`. All 112 built-in writes matched. Of the REST cases, 651 reads and 615 writes matched. IrnBru required Secret Disclosure for 28 operations involving tokens, runner configuration, secret scanning or signed report links. Seven Actions and migration downloads remained Unknown because redirects can expose temporary credentials.

The REST audit checks both generations of the signed CLI. The helper treats a missing `redacts_api_redirects` XPC field as false. When the client reports redaction, the four Actions log downloads move to Read Only for untraced, uncached GET and HEAD requests. Artifact and migration archive downloads still require review.

The regular tests exercise invented routes, method inference, query strings, placeholders and disclosure exceptions. To repeat the full REST comparison against AV’s method rule, run the [offline audit](../../Tests/IrnBruAuthorizationTests/GitHubRESTParityTests.swift) with the pinned description. No authenticated API calls are made.

```sh
curl -fsSL https://raw.githubusercontent.com/github/rest-api-description/b773c8cab42a20659b8aa3a5f26704a23e7bebb2/descriptions/api.github.com/api.github.com.json -o /tmp/github-rest.json
IRNBRU_GITHUB_OPENAPI=/tmp/github-rest.json swift test --filter githubRESTParityWithAutomicVault
```

When updating the snapshot, review added operations for credential-bearing responses and signed links before changing the expected count. The method fallback cannot identify new disclosures by itself. IrnBru retains HEAD as a read, caching as a local write for reads, and review for indirect input, unsupported headers, tracing, malformed requests and custom hosts.

## December 3 gate verification

The earlier audit compared the inventory of all 12 Isotopes. Its command replay covered GitHub fixtures and 25 AWS examples. A byte-identical read-operation catalog could still give a different gate decision when a required argument such as SSM’s `--target` reached IrnBru’s separate option check.

The regular Swift tests replay AV 4.25.3’s GitHub and AWS command fixtures. A second suite constructs credential-use requests for every packaged credential tool and checks their classifications and launcher allow, approval and deny decisions. Adding a packaged tool without adding a fixture fails the coverage check. All requests use synthetic evidence. [AV fixture replay](../../Tests/IrnBruAuthorizationTests/AutomicVaultFixtureTests.swift) · [Isotope gate tests](../../Tests/IrnBruAuthorizationTests/IsotopeGateBoundaryTests.swift)

| Command or family | Verified gate |
| --- | --- |
| `aws ssm get-connection-status --target ID` | Read Only. Required scalar resource identifiers for catalogued reads are generated from the digest-checked pinned AWS CLI service models. The generator runs at development time. The helper consults the checked-in operation-specific rules. |
| `aws devicefarm list-artifacts --arn ARN --type FILE` | Read Only. Device Farm reads also accept reviewed filters and pagination options declared by each operation in the pinned service model. |
| `railway run npm test` | Secret Disclosure for child commands passed to run, shell and local. |
| `railway variables rm KEY`, `railway deploy -t postgres` | Write Access, including the documented variable-delete aliases and template selector. The AV service and volume family write boundary also applies to their recognized list/status forms. |
| `doctl compute droplet list --format ID,Name` | Read Only for combinations of reviewed columns. Auth init takes Secret Disclosure. |
| `fly secrets import -a APP` | Write Access with matching worker command context. A mismatched worker command goes to review. |
| `supabase inspect db index-stats --remote` | Read Only. A custom URL still goes to review. |

Keep the stronger credential boundary where AV’s prefix or default classification omits a material effect. Supabase status and AWS secret-returning reads require disclosure. GitHub API token issuance requires disclosure and API response caching requires local write. File-backed AWS inputs, custom endpoints, tracing, and unreviewed flags or command tails can require approval. The fixtures cover the shipped credential gate and selected invocations. A provider’s CLI can have other options with different effects.

AWS write rules use selected mutation verbs from the same pinned models. Each generated command has its own value options and boolean flags. IAM, STS, credential-related names and sensitive responses are excluded from automatic write classification. Sensitive inputs and blob options are omitted. The helper keeps explicit rules for disclosure, elevated operations and CLI customizations. Review the generated diff on vendor updates, especially operations returning credentials or signed URLs that lack sensitivity annotations.

AWS authorization history shows known command and option names without their values. The display-only catalogue covers pinned operations without read or write rules and grants no access. Device Farm scheduling uses Write Access. Creating an upload issues a presigned PUT URL and requires the disclosure gate.

To regenerate the AWS read selectors, write rules and history names, run `python3 Scripts/internal/aws-command-policy.py /path/to/aws/vendor` using the pinned vendor tree. Run `swift test` to verify the resulting gates. [Policy generator](../../Scripts/internal/aws-command-policy.py) · [AWS tests](../../Tests/IrnBruAuthorizationTests/AWSInvocationTests.swift)

## Other differences across the shipped integrations

| Integration | Finding |
| --- | --- |
| AWS | The read-operation catalog is byte-for-byte identical in the two revisions. The outer policy changed. AV generally fell back to a write after checking elevated credential use and known reads. IrnBru reviews options and explicitly distinguishes token issuance, known mutations and unknown operations. In AV’s 13 read-predicate fixtures, IrnBru returned 10 reads, handled help/version as metadata, and classified IAM list-users as elevated on a plain default profile. AV also checked for long-lived credential use before its read predicate. All 12 negative fixtures remained outside Read Only. |
| GitHub transport | AV’s compatibility path could use a registered Git HTTPS operation to classify credential use. IrnBru has Git-over-SSH controls and classifies standalone `gh auth git-credential` as disclosure. The legacy `av::` transport is already deprecated in AV. It is a migration concern for users with old remotes. |
| Supabase | AV’s table labels `status` read-only. IrnBru labels it disclosure because status can print local connection details and keys. Copying the old classification would lower the required permission. |
| Google Cloud | AV’s gate dispatcher returned Unknown for gcloud. IrnBru has reviewed reads, writes and disclosures. For example, `gcloud projects list` is Read Only. |
| Azure, Cloudflare cf, Firebase, Vercel and Keyring | These five IrnBru packages have no same-tool entry in AV’s registered hardener inventory. AV’s Wrangler integration is a different CLI. Keyring has exact get/set/del handling. A detector for software or credentials is separate from a working credential gate. |

[AV AWS and GitHub gate dispatch](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/menu-helper/Sources/MenubarHelper/main.swift#L10924-L10979) · [AWS classifier](../../Sources/IrnBruAuthorization/AWSInvocation.swift) · [Deprecated AV Git transport](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/gh_cli.md#git-https-transport-deprecated) · [IrnBru integration inventory](../Isotopes/README.md)

## Integrations without a corresponding IrnBru Isotope

AV registers 30 named hardeners and another 40 environment-wrapper hardeners after deduplicating doctl and hcloud. Seven of the 70 correspond to IrnBru Isotopes when tool aliases are normalized: AWS, DigitalOcean, Fly, gcloud, GitHub, Railway and Supabase. The other 63 are listed below. This counts registered integrations. A package can still be installable through IrnBru, and IrnBru’s package-execution controls cover a different job from a credential Isotope.

| AV source | Entries without a corresponding IrnBru Isotope |
| --- | --- |
| Named hardeners (24) | aliyun-cli, brew, codex, docker, emudhra, fastly-cli, goat, hcloud, kubectl, openhue-cli, opentofu, ordercli, oxide-cli, plumber, podman, rclone, sqlcmd, stripe, sudo, terraform, uaa-cli, uv, wakatime-cli, wrangler |
| Environment wrappers (39) | akamai, algolia, argocd, ast-cli, buf, censys, checkov, circleci, civo, cloudsmith-cli, composer, glab, gotify, gptcommit, grafanactl, heroku, huggingface-cli, jfrog-cli, k6, luarocks, minio-mc, netlify-cli, node, pnpm, pulumi, qwen-code, runpodctl, s3cmd, sentry-cli, snowflake-cli, snyk, transifex-cli, travis, twine, vagrant, vault, virustotal-cli, vultr, wsk |

Three named hardeners (codex, sudo and emudhra) are registered as ungated in AV. Those three hardeners protect software through other mechanisms. IrnBru’s cloud rollout already distinguishes package hardeners, detectors and signed integrations. Remote Mac and iPhone approvals are deferred. [AV hardener registry](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/mod.rs#L337-L386) · [AV wrapper registry](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/env_wrapper.rs#L8162) · [IrnBru cloud rollout](cloud-cli-isotope-plan.md) · [Remote approval issue](https://github.com/irnbru-pm/irnbru/issues/30)

## Earlier audit verification and limits

The replay used the six argument arrays in AV’s `runGhReadOnlySelfCheck` against IrnBru’s real classifier. They contain 55 reads, 9 writes, 8 local writes, 10 disclosures, 18 unknowns and 28 cases that must qualify for neither read nor local write. All **128 classification expectations passed** in the fixture replay. Counts are assertions, so a command can occur in more than one group. The old self-check’s separate UI and temporary-grant assertions were outside this replay. The AWS replay used the two arrays in `runAwsReadOnlySelfCheck` and a synthetic default profile. Neither replay contacted a provider.

The inventory comparison covers registered hardeners and all 12 shipped IrnBru Isotopes. The behavioral comparison covers the pinned fixtures and selected commands above. Live OAuth, provider permissions, upgrades, hardware-backed signing and full application feature parity were outside this audit. [Pinned AV self-checks](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/menu-helper/Sources/MenubarHelper/main.swift#L19513-L19700)
