# Automic Vault compatibility audit

Compared Automic Vault 4.25.3 (`b5c492d6`) with IrnBru before this change (`8f083c3`) and after the GitHub fix (`3ce1379`). The original publish script’s three release lookups already classified as reads before this audit. Replaying the older product’s own GitHub checks exposed three *other* regressions. All three are now covered.

## GitHub direct API handling

| Request | Before | After |
| --- | --- | --- |
| `gh api --method=GET -f per_page=1 search/issues` | Unknown | Read Only |
| A GraphQL pull-request query with variables and `--hostname github.com` after the subcommand | Unknown | Read Only |
| `gh api -X POST repos/OWNER/REPO/dispatches` | Unknown | Write Access |
| A reviewed GET with the standard Accept or API-version header written as `--header=…` | Unknown | Read Only |
| A reviewed GET with `--cache 1h` | Unknown | Local Write, because gh can persist the response |
| A GraphQL query supplied as `-F query=@-` | Unknown with generic argument guidance | Unknown with an explanation of the standard-input boundary and guidance for non-sensitive inline queries |

The public GitHub hostname is recognized in both option positions. Explicit custom hostnames on direct API calls go to review in either position. Enterprise-host parity would need a check against the authenticated host for the selected credential. [IrnBru parser](../../Sources/IrnBruAuthorization/GitHubPolicy.swift) · [Regression tests](../../Tests/IrnBruAuthorizationTests/GitHubPolicyTests.swift)

**Why the fallback differs.** Automic Vault inferred a GET when there were no fields or explicit method, then generally accepted a single REST endpoint as read-only. Its outer classifier treated remaining `gh api` requests as mutations. For example, that grants ordinary Write Access to a POST that creates an Actions runner registration token. IrnBru classifies the token as disclosure. Method alone also tells us little about what a GET returns. GitHub’s artifact download GET returns a temporary URL for the archive. IrnBru keeps route checks, arbitrary headers, verbose tracing, and unreviewed requests behind the applicable review boundary. Ordinary REST filters beyond the reviewed pagination parameters can still reach Unknown when expressed in the URL. [Automic Vault dispatcher and parser](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/menu-helper/Sources/MenubarHelper/main.swift#L11480-L11630) · [GitHub artifact download response](https://docs.github.com/en/rest/actions/artifacts#download-an-artifact)

## December 3 gate verification

The earlier audit compared the inventory of all 12 Isotopes. Its command replay covered GitHub fixtures and 25 AWS examples. A byte-identical read-operation catalog could still give a different gate decision when a required argument such as SSM’s `--target` reached IrnBru’s separate option check.

The regular Swift tests now replay AV 4.25.3’s GitHub and AWS command fixtures. A second suite constructs credential-use requests for every packaged credential tool and checks their classifications and launcher allow, approval and deny decisions. Adding a packaged tool without adding a fixture fails the coverage check. All requests use synthetic evidence. [AV fixture replay](../../Tests/IrnBruAuthorizationTests/AutomicVaultFixtureTests.swift) · [Isotope gate tests](../../Tests/IrnBruAuthorizationTests/IsotopeGateBoundaryTests.swift)

| Command or family | Verified gate |
| --- | --- |
| `aws ssm get-connection-status --target ID` | Read Only. Required scalar resource identifiers for catalogued reads are generated from the digest-checked AWS CLI 2.39.3 service models. The generator runs at development time. The helper consults the checked-in operation-specific rules. |
| `railway run npm test` | Secret Disclosure for child commands passed to run, shell and local. |
| `railway variables rm KEY`, `railway deploy -t postgres` | Write Access, including the documented variable-delete aliases and template selector. The AV service and volume family write boundary also applies to their recognized list/status forms. |
| `doctl compute droplet list --format ID,Name` | Read Only for combinations of reviewed columns. Auth init takes Secret Disclosure. |
| `fly secrets import -a APP` | Write Access with matching worker command context. A mismatched worker command goes to review. |
| `supabase inspect db index-stats --remote` | Read Only. A custom URL still goes to review. |

Keep the stronger credential boundary where AV’s prefix or default classification omits a material effect. Supabase status and AWS secret-returning reads require disclosure. GitHub API token issuance requires disclosure and API response caching requires local write. File-backed AWS inputs, custom endpoints, tracing, and unreviewed flags or command tails can require approval. The fixtures cover the shipped credential gate and selected invocations. A provider’s CLI can have other options with different effects.

To regenerate the AWS resource selectors, run `python3 Scripts/internal/aws-read-selectors.py /path/to/aws/vendor` using the pinned vendor tree. Run `swift test` to verify the resulting gates. [Selector generator](../../Scripts/internal/aws-read-selectors.py) · [AWS tests](../../Tests/IrnBruAuthorizationTests/AWSInvocationTests.swift)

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

Three named hardeners (codex, sudo and emudhra) are registered as ungated in AV. Those three hardeners protect software through other mechanisms. IrnBru’s cloud rollout already distinguishes package hardeners, detectors and signed integrations. Its integration plan also explicitly defers remote Mac/iPhone approvals. [AV hardener registry](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/mod.rs#L337-L386) · [AV wrapper registry](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/env_wrapper.rs#L8162) · [IrnBru cloud rollout](cloud-cli-isotope-plan.md) · [IrnBru integration plan](irnbru-integration-plan.md)

## Earlier audit verification and limits

The replay used the six argument arrays in AV’s `runGhReadOnlySelfCheck` against IrnBru’s real classifier. They contain 55 reads, 9 writes, 8 local writes, 10 disclosures, 18 unknowns and 28 cases that must qualify for neither read nor local write. All **128 classification expectations passed** after the change. Counts are assertions, so a command can occur in more than one group. The old self-check’s separate UI and temporary-grant assertions were outside this replay. The AWS replay used the two arrays in `runAwsReadOnlySelfCheck` and a synthetic default profile. Neither replay contacted a provider.

The inventory comparison covers registered hardeners and all 12 shipped IrnBru Isotopes. The behavioral comparison covers the pinned fixtures and selected commands above. Live OAuth, provider permissions, upgrades, hardware-backed signing and full application feature parity were outside this audit. [Pinned AV self-checks](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/menu-helper/Sources/MenubarHelper/main.swift#L19513-L19700)
