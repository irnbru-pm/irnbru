# Credential coverage in IrnBru 0.3.0 and Automic Vault 4.25.3

Reviewed 16 December 2026 for [#51](https://github.com/irnbru-pm/irnbru/issues/51). Sources are [IrnBru 2c255221](https://github.com/irnbru-pm/irnbru/tree/2c255221e374451793798bd787459446cbe3624b) and [AV b5c492d6](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src). Versions describe the source snapshots. No released binary equivalence is assumed.

## Decisions for adopters

1. Inventory credentials before switching. AV has 70 registered hardeners after deduplication. Seven overlap with the twelve [IrnBru Isotopes](../../Isotopes/README.md). Installing a formula does not transfer AV secrets or preserve its policy. Pay particular attention to Terraform, container registries, kubeconfig, npm and uv.
2. Recheck the trust boundary for Fly. AV's generic stub passes credentials to a selected executable that may be replaceable. IrnBru uses a signed launcher and patched worker. Neither prevents a separately configured client using its own independent credentials.
3. Review saved grants against the [command fixtures](automic-vault-parity.md). In particular, Supabase status can reveal keys, GitHub credential output can reveal a token, and Google Cloud has reviewed commands that AV classified as Unknown. Matching command names do not imply matching authority.
4. Test nested callers before granting unattended access to a launcher. [#17](https://github.com/irnbru-pm/irnbru/issues/17) tracks attribution of package lifecycle scripts. A visible parent is insufficient evidence that it supplied the command.

## How to read the tables

Each row describes source behavior. A dash means no matching IrnBru credential gate was identified in the shipped inventory. The status of an ordinary package with that name is separate. The links in the first column point to AV's implementation notes at the reviewed revision. The [registry](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/mod.rs#L337-L386) distinguishes gated and ungated entries.

For gated AV entries, the [helper](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/menu-helper/Sources/MenubarHelper/main.swift#L10860-L10979) resolves launcher requirements and runtime protection against a gate default or override. A weaker runtime can require review. An allowed credential request releases authority to the selected target. Refusal prevents that release. This does not imply that every invocation requires a prompt, that all alternative credential sources are disabled, or that the tool loses access to a value it already received. The three ungated entries below change local configuration instead.

| AV hardener | Protected operation and scope | IrnBru counterpart |
| --- | --- | --- |
| [aliyun-cli](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/aliyun_cli.md) | External provider releases AccessKey or STS credentials to verified aliyun. | — |
| [aws](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/aws_cli.md) | Official CLI and launcher use Keychain-backed access keys. | [AWS](../Isotopes/aws.md) mediates named profiles, roles and [SSO](../Isotopes/aws-sso.md). Unknown commands get separate review. |
| [doctl](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/doctl.md) | Native launcher injects a token into pinned doctl. | [DigitalOcean](../Isotopes/azure-and-digitalocean.md) routes context credentials through a patched worker. |
| [uv](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/uv_cli.md) | Protected uv and uvx use a private keyring helper for imported HTTP Basic entries. | [Python](../Integrations/uv.md) pins the tools. No equivalent import established. |
| [codex](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/codex.md) | No AV gate. Moves Codex login to its keyring setting and verifies login before removing plaintext. | Launcher verification does not migrate Codex credentials. |
| [docker](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/docker.md) | Registry credentials move to a helper used by the signed Docker CLI. | — |
| [goat](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/goat.md) | Patched target reads, refreshes and deletes a password session. DID and origin remain local. | — |
| [ordercli](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/ordercli.md) | Foodora OAuth, MFA and cookie state share one protected value. | — |
| [openhue-cli](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/openhue_cli.md) | Hue application key moves behind config reads and setup writes. Bridge address stays local. | — |
| [plumber](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/plumber.md) | One protected value holds the whole local configuration. Reading it exposes all configured connections. | — |
| [podman](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/podman.md) | Protected registry helper handles supported auth.json entries for the signed client. | — |
| [uaa-cli](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/uaa_cli.md) | Patched config access moves OAuth tokens into one value across contexts. | — |
| [railway](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/railway.md) | Patched client binds credentials to environment and host. | [Railway](../Isotopes/railway.md) mediates login, refresh and logout through a signed worker. |
| [rclone](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/rclone.md) | Verified password command unlocks the encrypted configuration for all remotes together. | — |
| [kubectl](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/kubectl.md) | ExecCredential replaces supported bearer and client key material in a selected kubeconfig. | — |
| [oxide-cli](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/oxide_cli.md) | Patched profile reads move tokens out of credentials.toml. Host and expiry remain visible. | — |
| [fastly-cli](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/fastly_cli.md) | Named static tokens are restricted to the official API endpoint. | — |
| [sqlcmd](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/sqlcmd.md) | Basic passwords are bound to the client and connection context. | — |
| [hcloud](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/hcloud.md) | Native launcher injects a token into pinned hcloud for catalogued commands. | — |
| [brew](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/homebrew.md) | Deprecated execution gate remains for existing installations. | [Package review](../ADR/0048-approve-resolved-bottles-before-preparation.md) governs bru transactions. It does not intercept brew. |
| [gh](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/gh_cli.md) | Signed fork mediates token use and disclosure. | [GitHub](../Isotopes/gh.md) treats standalone Git credential output as disclosure. See the [fixture comparison](automic-vault-parity.md). |
| [gcloud](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/gcloud.md) | Pinned SDK and interpreter use AV custody. | [Google Cloud](../Isotopes/gcloud.md) classifies reviewed operations where the older dispatcher returned Unknown. |
| [wrangler](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/wrangler.md) | Sealed Node runtime handles OAuth login and use. | Cloudflare cf is a different executable. |
| [stripe](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/stripe_cli.md) | Patched CLI uses authenticated storage for Stripe credentials. | — |
| [sudo](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/sudo.md) | No AV gate. Privileged PAM change adds Touch ID with password fallback. | — |
| [emudhra](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/emudhra.md) | No AV gate. Privileged CA bundle edit with backup. | — |
| [supabase](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/supabase.md) | Signed client migrates legacy access tokens. | [Supabase](../Isotopes/supabase.md) uses profile-specific helper requests and treats status as disclosure. |
| [wakatime-cli](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/wakatime_cli.md) | Native helper supplies a global API key to the verified editor tooling target. | — |
| [terraform](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/terraform.md) | Vendor-signed target uses host-bound get, store and forget operations. | — |
| [opentofu](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/opentofu.md) | AV-signed target shares Terraform host secrets but has its own gate. | — |

## Environment wrappers

The [wrapper implementation](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/env_wrapper.rs#L97-L164) checks the stub and recognizes some commands that need no secrets. The [registry](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/env_wrapper.rs#L8162) excludes doctl and hcloud from generic gate registration because their named hardeners take precedence. The 40 remaining entries select a target from PATH during setup and embed its path in a privileged stub. The stub requests AV injection. A refusal withholds the requested values. The wrapper does not seal the target. Replacing that file can expose injected values. Assignment entries can supply several variables. Direct invocations outside the stub have no such injection guarantee.

| AV wrapper | Command | Requested values | IrnBru counterpart |
| --- | --- | --- | --- |
| akamai | `akamai` | `AKAMAI_ENV_ASSIGNMENTS` | — |
| algolia | `algolia` | `ALGOLIA_ENV_ASSIGNMENTS` | — |
| argocd | `argocd` | `ARGOCD_AUTH_TOKEN` | — |
| ast-cli | `cx` | `CX_APIKEY`, `CX_CLIENT_SECRET` | — |
| buf | `buf` | `BUF_TOKEN` | — |
| censys | `censys` | `CENSYS_API_ID`, `CENSYS_API_SECRET`, `CENSYS_ASM_API_KEY` | — |
| checkov | `checkov` | `BC_API_KEY` | — |
| circleci | `circleci` | `CIRCLECI_CLI_TOKEN` | — |
| civo | `civo` | `CIVO_TOKEN` | — |
| cloudsmith-cli | `cloudsmith` | `CLOUDSMITH_API_KEY` | — |
| composer | `composer` | `COMPOSER_AUTH` | — |
| flyctl | `flyctl` / `fly` | `FLY_ACCESS_TOKEN` | [Fly](../Isotopes/fly.md) uses a signed worker and helper-managed sessions. |
| glab | `glab` | `GLAB_ENV_ASSIGNMENTS` | — |
| gotify | `gotify` | `GOTIFY_TOKEN` | — |
| gptcommit | `gptcommit` | `GPTCOMMIT__OPENAI__API_KEY` | — |
| grafanactl | `grafanactl` | `GRAFANACTL_ENV_ASSIGNMENTS` | — |
| heroku | `heroku` | `HEROKU_API_KEY` | — |
| huggingface-cli | `hf` | `HF_TOKEN` | — |
| jfrog-cli | `jf` / `jfrog` | `JFROG_ENV_ASSIGNMENTS` | — |
| k6 | `k6` | `K6_CLOUD_TOKEN` | — |
| luarocks | `luarocks` | `LUAROCKS_API_KEY` | — |
| minio-mc | `mc` | `MINIO_MC_HOST_ENV` | — |
| netlify-cli | `netlify` | `NETLIFY_AUTH_TOKEN` | — |
| node | `npm` | `NODE_AUTH_TOKEN` | [Node](../Integrations/node.md) packages npm. No corresponding token gate. |
| pnpm | `pnpm` | `NODE_AUTH_TOKEN` | — |
| pulumi | `pulumi` | `PULUMI_ACCESS_TOKEN` | — |
| qwen-code | `qwen` | `QWEN_ENV_ASSIGNMENTS` | — |
| runpodctl | `runpodctl` | `RUNPOD_API_KEY` | — |
| s3cmd | `s3cmd` | `S3CMD_ENV_ASSIGNMENTS` | — |
| sentry-cli | `sentry-cli` | `SENTRY_AUTH_TOKEN` | — |
| snowflake-cli | `snow` | `SNOWFLAKE_ENV_ASSIGNMENTS` | — |
| snyk | `snyk` | `SNYK_ENV_ASSIGNMENTS` | — |
| transifex-cli | `tx` | `TRANSIFEX_ENV_ASSIGNMENTS` | — |
| travis | `travis` | `TRAVIS_TOKEN` | — |
| twine | `twine` | `TWINE_ENV_ASSIGNMENTS` | — |
| vagrant | `vagrant` | `VAGRANT_CLOUD_TOKEN` | — |
| vault | `vault` | `VAULT_TOKEN` | — |
| virustotal-cli | `vt` | `VTCLI_APIKEY` | — |
| vultr | `vultr-cli` | `VULTR_API_KEY` | — |
| wsk | `wsk` | `WHISK_AUTH` | — |

## Additional IrnBru integrations

All five use [helper decisions](../../Sources/IrnBruHelper/ToolApprovals.swift) on the authenticated managed path. A denial blocks the requested helper operation. Detection of an upstream cache is separate from custody.

| IrnBru Isotope | What receives authority | AV comparison |
| --- | --- | --- |
| [Azure](../Isotopes/azure-and-digitalocean.md) | Signed SDK with private CPython and patched MSAL cache | Azure detector |
| [Cloudflare cf](../Isotopes/cf.md) | Sealed dispatcher and Node runtime use managed profiles | cf detector, separate Wrangler hardener |
| [Firebase](../Isotopes/firebase.md) | Login and token lifecycle through the managed client | Firebase detector |
| [Vercel](../Isotopes/vercel.md) | vercel and vc share the managed auth store | Vercel detector |
| [Keyring](../Isotopes/secret-store-protocol.md) | Verified launcher and private worker socket bind get, set and delete to an entry | No matching registered hardener |

IrnBru also provides [SSH authentication](../Integrations/ssh-agent.md) and [GPG signing](../Integrations/gpg-signing.md). These authorize signatures and keep private keys out of the requesting client. [Blessed Scripts](../Integrations/blessed-scripts.md) scope use to reviewed scripts. None of these three is counted as a separately distributed Isotope. AV's registered hardener list does not establish whether its other subsystems offer equivalent features.

## Shared enforcement and remaining checks

| Boundary | AV evidence | IrnBru evidence and consequence |
| --- | --- | --- |
| Caller and IPC | The [GitHub implementation](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/gh_cli.md) binds a signed gate client and target. Generic wrappers have a weaker target guarantee. | [Client peer checks](../../Isotopes/README.md) authenticate the helper. [Execution identity](../../Sources/IrnBruAuthorization/ExecutionIdentity.swift) checks the live target and ancestors. A protected path can be replaced by root. |
| Policy and revocation | [Policy resolution](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/menu-helper/Sources/MenubarHelper/main.swift#L10860-L10979) uses launcher runtime and overrides. AV storage permissions and revocation races remain unverified. | [Windows](../ADR/0057-two-minute-approval-windows.md) renew on successful matching use. End a window to stop future matching use. Revoking a grant cannot retract a disclosed credential. |
| Installation and updates | [AWS](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/aws_cli.md) verifies the vendor package. [Supabase](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/hardeners/supabase.md) supports tap and direct installs. Recheck the actual path in use. | [Reviewed pins](../../Isotopes/README.md) and privileged publication are separate from ordinary [bottle preparation](../ADR/0048-approve-resolved-bottles-before-preparation.md). |
| Sandbox | Installing a protected wrapper alone leaves the selected target replaceable. Full AV sandbox coverage is unverified. | [Preparation restrictions](../../Native/bru/src/preparation_sandbox.rs) apply to package work. An approved CLI can use the credential in its process. |
| Visibility | [Detector metadata](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/detectors/metadata.json) lists watch paths and periodic checks. Detection does not record every credential use. | [Gate history](../../Sources/IrnBruApp/GateHistoryView.swift) shows decisions. [Diagnostics](../../Sources/IrnBruAuthorization/RequestLedger.swift) deliberately omit resource names and arbitrary argument values. Do not rely on history to reconstruct a full request. |

### Verification limits

The local Swift run reported 596 tests, including 20 skips, with no failures. [AV command fixtures](../../Tests/IrnBruAuthorizationTests/AutomicVaultFixtureTests.swift), [gate boundary tests](../../Tests/IrnBruAuthorizationTests/IsotopeGateBoundaryTests.swift) and [window tests](../../Tests/IrnBruAuthorizationTests/TemporaryAccessTests.swift) exercise IrnBru behavior. They do not execute the AV distribution. The AWS setup smoke test used a substitute worker with a temporary configuration. The real CLI was stopped at the start URL prompt. Live OAuth, hardware-backed signing, fresh installations, sandbox equivalence and AV revocation under concurrency remain unverified. No new exploit or provider-side permission difference was established.

## Detector inventory

The [detector registry](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/detectors/mod.rs) loads [160 finding configurations](https://github.com/automic-vault/automic-vault/blob/b5c492d68cb0dc6b4b8315bf6416c7d5bf97cf09/src/isotopes/detectors/metadata.json). Some modules emit multiple kinds of findings. The first watch path and count of other paths identify the monitored surface. Periodic means the configuration requests a periodic scan. A related IrnBru tool does not imply an equivalent scanner, or that the tool reads the watched file.

| AV finding | First watch path | Periodic | Related IrnBru tool |
| --- | --- | --- | --- |
| acli | `~/.config/acli/confluence_config.yaml` (+7) | No | — |
| akamai | `${AKAMAI_EDGERC:-$HOME/.edgerc}` | No | — |
| algolia | `${XDG_CONFIG_HOME:-$HOME/.config}/algolia/config.toml` | No | — |
| aliyun-cli | `~/.aliyun/config.json` | No | — |
| ansible | `${ANSIBLE_GALAXY_TOKEN_PATH:-$HOME/.ansible/galaxy_token}` | No | — |
| antigravity-cockpit | `~/.antigravity_cockpit/credentials.json` | No | — |
| argocd | `$ARGOCD_CONFIG_DIR/config` (+3) | No | — |
| ast-cli | `$CX_CONFIG_FILE_PATH` (+1) | No | — |
| astra | `$XDG_CONFIG_HOME/astra/.astrarc` (+1) | No | — |
| atuin | `$XDG_DATA_HOME/atuin/key` (+3) | No | — |
| aws-cli-credentials-file | `$AWS_SHARED_CREDENTIALS_FILE` (+1) | No | AWS |
| aws-cli-legacy-plugins | `$AWS_CONFIG_FILE` (+1) | No | AWS |
| aws-cli-login-cache | `~/.aws/login/cache/*.json` | No | AWS |
| aws-sso-cli | `~/.aws/sso/cache/*.json` (+1) | No | AWS SSO |
| aws-vault | `~/.aws/config` (+1) | No | — |
| azure-cli | `$AZURE_CONFIG_DIR/msal_token_cache.json` (+5) | No | Azure |
| bash | `~/.bashrc` (+4) | No | — |
| bitwarden-cli | `$BITWARDENCLI_APPDATA_DIR/data.json` (+1) | No | — |
| buf | `~/.netrc` | No | — |
| bun | `$XDG_CONFIG_HOME/.bunfig.toml` (+1) | No | — |
| cariddi-persisted-output | `~/output-cariddi/secrets/**` | No | — |
| cariddi-shell-history | `~/.zsh_history` (+2) | No | — |
| censys | `~/.config/censys/censys.cfg` | No | — |
| certbot | `~/.config/letsencrypt/**` (+2) | No | — |
| checkov | `~/.bridgecrew/credentials` | No | — |
| circleci | `~/.circleci/cli.yml` | No | — |
| civo | `$CIVO_CONFIG` (+1) | No | — |
| cloudflare-cf | `~/Library/Preferences/cloudflare/config/*.json` (+5) | Yes | cf |
| cloudflare-wrangler | `~/Library/Preferences/.wrangler/config/*.toml` (+7) | Yes | — |
| cloudflared | `~/.cloudflared/**` (+2) | No | — |
| cloudsmith-cli | `~/Library/Application Support/cloudsmith/credentials.ini` (+1) | No | — |
| codex | `${CODEX_HOME:-$HOME/.codex}/auth.json` | No | — |
| composer | `$COMPOSER_HOME/auth.json` (+3) | No | — |
| curl | `~/.netrc` (+1) | No | — |
| databricks | `~/.databrickscfg` (+4) | No | — |
| dcos-cli | `$DCOS_DIR/clusters/*/dcos.toml` (+1) | No | — |
| docker-credential-helpers | `$DOCKER_CONFIG/config.json` (+1) | No | — |
| docker-registry-credentials | `$DOCKER_CONFIG/config.json` (+2) | No | — |
| docker-credential-helper | `$DOCKER_CONFIG/config.json` (+1) | No | — |
| docker-machine | `~/.docker/machine/**` | No | — |
| doctl | `$DIGITALOCEAN_CONFIG` (+3) | No | doctl |
| dropbox-uploader | `~/.dropbox_uploader` | No | — |
| envchain | `~/.zsh_history` (+2) | No | — |
| fastlane | `~/.fastlane/spaceship/**` (+1) | No | — |
| fastly | `$XDG_CONFIG_HOME/fastly/config.toml` (+2) | No | — |
| fauna-shell | `~/.fauna/credentials/account_keys` (+1) | No | — |
| firebase-cli | `~/.config/configstore/firebase-tools.json` | No | Firebase |
| flyctl | `~/.fly/config.yml` | No | Fly |
| gallery-dl | `$XDG_CONFIG_HOME/gallery-dl/config.json` (+2) | No | — |
| gcli | `$XDG_CONFIG_HOME/gcli/config` (+1) | No | — |
| gemini-cli | `~/.gemini/oauth_creds.json` | No | — |
| gh-cli-hosts-token | `$GH_CONFIG_DIR/hosts.yml` (+2) | No | gh |
| gh-cli-keychain-access | No path listed | Yes | gh |
| git-credential-fill | `~/.gitconfig` (+2) | Yes | — |
| git-credential-oauth | `~/.gitconfig` (+2) | No | — |
| git-credentials-file | `~/.git-credentials` (+3) | No | — |
| glab | `$GLAB_CONFIG_DIR/config.yml` (+3) | No | — |
| goat | `$XDG_STATE_HOME/goat/auth-session.json` (+1) | No | — |
| gotify | `$XDG_CONFIG_HOME/gotify/cli.json` (+1) | No | — |
| gptcommit | `~/.config/gptcommit/config.toml` | No | — |
| grafanactl | `$XDG_CONFIG_HOME/grafanactl/config.yaml` (+1) | No | — |
| graphite | `$XDG_CONFIG_HOME/graphite/auth` (+3) | No | — |
| hcloud | `$HCLOUD_CONFIG` (+2) | No | — |
| helm | `$HELM_REPOSITORY_CONFIG` (+2) | No | — |
| heroku | `$NETRC` (+1) | No | — |
| httpie | `$XDG_CONFIG_HOME/httpie/sessions/**/default.json` (+2) | No | — |
| huggingface-cli | `~/.cache/huggingface/token` | No | — |
| imap-backup | `~/.imap-backup/config.json` | No | — |
| jfrog-cli | `~/.jfrog/jfrog-cli.conf.v6` | No | — |
| k6 | `~/Library/Application Support/k6/config.json` (+1) | No | — |
| kubernetes-cli | `$KUBECONFIG` (+1) | No | — |
| luarocks | `$XDG_CONFIG_HOME/luarocks/upload_config.lua` (+2) | No | — |
| maestro | `~/.mobiledev/authtoken` (+1) | No | — |
| macOS | No path listed | Yes | — |
| mariadb | `~/.my.cnf` | No | — |
| maven | `~/.m2/settings.xml` | No | — |
| mcp-remote | `$MCP_REMOTE_CONFIG_DIR/**/server_tokens.json` (+1) | No | — |
| mercurial | `~/.hgrc` (+2) | No | — |
| midnight-commander | `$XDG_CONFIG_HOME/mc/**` (+1) | No | — |
| minio-mc | `~/.mc/config.json` | No | — |
| mkcert | `$CAROOT/rootCA-key.pem` (+1) | No | — |
| mongodb-atlas-cli | `~/Library/Application Support/atlascli/config.toml` (+2) | No | — |
| mycli | `~/.myclirc` (+2) | No | — |
| mysql | `~/.my.cnf` | No | — |
| mysql-client | `~/.my.cnf` | No | — |
| mysql@8.0 | `~/.my.cnf` | No | — |
| mysql@8.4 | `~/.my.cnf` | No | — |
| netlify-cli | `~/Library/Preferences/netlify/config.json` (+1) | No | — |
| node | `$NPM_CONFIG_USERCONFIG` (+1) | No | — |
| node@18 | `$NPM_CONFIG_USERCONFIG` (+1) | No | — |
| npm | `$NPM_CONFIG_USERCONFIG` (+1) | No | Node distribution |
| nuget | `$XDG_CONFIG_HOME/NuGet/NuGet.Config` (+2) | No | — |
| oauth2l | `~/.oauth2l` | No | — |
| oci-cli | `$OCI_CLI_CONFIG_FILE` (+1) | No | — |
| opencode | `$XDG_DATA_HOME/opencode/auth.json` (+5) | No | — |
| openhue-cli | `$XDG_CONFIG_HOME/openhue/config.yaml` (+1) | No | — |
| openssh | `~/.ssh/config` (+1) | No | SSH agent |
| openssl@3 | `~/.ssl/**` (+3) | No | — |
| openstackclient | `~/.config/openstack/clouds.yaml` (+1) | No | — |
| opentofu | `~/.terraform.d/credentials.tfrc.json` | No | — |
| openvpn | `~/.openvpn/**` (+4) | No | — |
| ordercli | `~/Library/Application Support/ordercli/config.json` (+2) | No | — |
| ossutil | `~/.ossutilconfig` | No | — |
| oxide-cli | `~/.config/oxide/credentials.toml` | No | — |
| perl | `~/.cpan/CPAN/MyConfig.pm` (+2) | No | — |
| phylum-cli | `$XDG_CONFIG_HOME/phylum/settings.yaml` (+1) | No | — |
| pianobar | `$XDG_CONFIG_HOME/pianobar/config` (+2) | No | — |
| plumber | `~/.batchsh/plumber.json` | No | — |
| pnpm-auth-token | `$NPM_CONFIG_USERCONFIG` (+1) | No | — |
| pnpm-minimum-release-age | `$NPM_CONFIG_USERCONFIG` (+4) | No | — |
| podman | `$REGISTRY_AUTH_FILE` (+3) | No | — |
| poetry | `$XDG_CONFIG_HOME/pypoetry/auth.toml` (+3) | No | — |
| pulumi | `$PULUMI_CREDENTIALS_PATH` (+2) | No | — |
| qwen-code | `~/.qwen/settings.json` | No | — |
| railway | `~/.railway/config.json` (+2) | No | Railway |
| rclone | `$RCLONE_CONFIG` (+3) | No | — |
| rsync | `~/.rsync_pass` (+4) | No | — |
| ruby | `~/.gem/credentials` | No | — |
| runpodctl | `~/.runpod/config.toml` (+1) | No | — |
| rust | `$CARGO_HOME/credentials.toml` (+3) | No | — |
| s3cmd | `~/.s3cfg` | No | — |
| sbt | `~/.sbt/.credentials` | No | — |
| secretlint-persisted-report | `~/secretlint-report.json` (+1) | No | — |
| secretlint-shell-history | `~/.zsh_history` (+2) | No | — |
| sentry-cli | `~/.sentryclirc` | No | — |
| shodan | `~/.shodan/api_key` (+2) | No | — |
| sip | No path listed | Yes | — |
| skopeo | `$XDG_CONFIG_HOME/containers/auth.json` (+1) | No | — |
| snowflake-cli | `~/.snowflake/config.toml` (+5) | No | — |
| snyk | `$XDG_CONFIG_HOME/configstore/snyk.json` (+1) | No | — |
| soracom-cli | `~/.soracom/default.json` | No | — |
| sqlcmd | `~/.sqlcmd/sqlconfig` | No | — |
| sshpass | `~/.zsh_history` (+2) | No | — |
| sslmate | `~/.sslmate` | No | — |
| stripe-cli | `$XDG_CONFIG_HOME/stripe/config.toml` (+1) | Yes | — |
| emudhra | `/etc/ssl/cert.pem` (+4) | Yes | — |
| sudo | `/etc/pam.d/sudo` (+1) | Yes | — |
| supabase | `$SUPABASE_HOME/access-token` (+1) | No | Supabase |
| tailscale | `/Library/Tailscale/tailscaled.state` (+4) | No | — |
| talosctl | `$TALOSCONFIG` (+2) | No | — |
| terraform | `~/.terraform.d/credentials.tfrc.json` | No | — |
| terraform-core | `~/.terraform.d/credentials.tfrc.json` | No | — |
| todoist-cli | `$XDG_CONFIG_HOME/todoist/config.json` (+3) | No | — |
| transifex-cli | `~/.transifexrc` | No | — |
| travis | `~/.travis/config.yml` | No | — |
| twine | `~/.pypirc` | No | — |
| uaa-cli | `~/.uaa/config.json` | No | — |
| uv | `$UV_CREDENTIALS_DIR/credentials.toml` (+2) | No | uv distribution |
| vagrant | `$VAGRANT_HOME/data/vagrant_login_token` (+1) | No | — |
| vault | `~/.vault-token` | No | — |
| vercel-cli | `~/Library/Application Support/com.vercel.cli/auth.json` (+7) | No | Vercel |
| virustotal-cli | `~/.vt.toml` | No | — |
| vultr | `~/Library/Application Support/vultr-cli.yaml` (+1) | No | — |
| wakatime-cli | `~/.wakatime.cfg` | No | — |
| wget | `~/.netrc` (+1) | No | — |
| wget2 | `~/.netrc` (+5) | No | — |
| wsk | `~/.wskprops` | No | — |
| yarn | `~/.yarnrc.yml` | No | — |
| yt-dlp | `~/.netrc` (+5) | No | — |
| zsh | `$ZDOTDIR/.zshenv` (+9) | No | — |
