# Google Cloud CLI

| macOS packaging | Details |
| --- | --- |
| What IrnBru runs | An IrnBru-signed bundle containing Google’s SDK, a pinned CPython runtime and the IrnBru credential adapter. |
| Upstream signature | In SDK 592.0.0 the macOS `gcloud` entry point is a shell script. The optional Python installer is notarized and signed by the Python Software Foundation (team `BMM5U3QVKW`), which also signs its interpreter. [SDK and Python packaging review](../Planning/cloud-cli-isotope-plan.md) |
| Why this integration | The Python signature identifies a general-purpose interpreter. Signing a dedicated launcher, runtime and SDK together lets the helper identify the specific client that gates OAuth credential access and refresh. |

IrnBru packages Google's CLI with a private Python runtime and a small credential-store adapter. You sign in through Google's browser flow. IrnBru stores the resulting user OAuth credential in the menu helper's private macOS Keychain group and applies the Google Cloud CLI execution policy whenever the installed CLI requests that credential. Saving, replacing and deleting a credential require explicit approval. A command can request more than one credential operation.

## Install and use

On Apple silicon, enable the privileged installer in IrnBru and keep the menu helper running. Install the reviewed package and confirm which command your shell selects.

```sh
bru install gcloud
command -v gcloud                    # /opt/bru/bin/gcloud
gcloud --version
gcloud auth login
gcloud auth list
gcloud projects list
gcloud auth revoke
```

Service commands and their flags use Google's normal dispatcher. For example, use `gcloud compute instances list --project=my-project --limit=5` or `gcloud run deploy --help`. Select a signed-in account with `--account=EMAIL`. IrnBru checks the execution policy when a command requests the managed credential. Commands requiring separately installed components, companion tools or unsupported authentication modes are subject to the limits below.

## Execution Control

Open **Google Cloud CLI** in the sidebar after installation to see saved accounts, edit launcher rules, review pending requests or end open approval windows. Gcloud has its own policy. It uses the same approval window, launcher verification, allow and deny controls, and machine-wide Touch ID setting as GitHub CLI and AWS CLI. An eligible approval can be reused by the same launcher process and task for the same account, project, billing project and access level. The window expires two minutes after the last successful use of that approval. [Approval windows](../adr/0057-two-minute-approval-windows.md)

The initial policy allows read-only use by an admitted launcher. The signed bootstrap rejects `--flags-file` before dispatch.

The approval shows the operation, account, project, billing project, command, working directory and observed launcher. **Deny** ends the credential request. An approval and any configured biometric check must complete while the original process, credential, policy revision and installed generation are still current. Help and account listing can run without releasing an OAuth credential.

Use an explicit configuration directory when trying the Isotope alongside another gcloud installation, for example `export CLOUDSDK_CONFIG="$HOME/.config/irnbru-gcloud"`. The SDK can write ordinary configuration, including the active account. The adapter keeps account names in `irnbru_accounts.json` in that directory. Installing the package alone leaves existing sessions in place.

## Migrate from Homebrew

Open **Help → Set Up IrnBru → Migrate from Homebrew**. Both package pickers recognize the official `gcloud-cli` cask and its former name `google-cloud-sdk` as one managed package, `gcloud`. Setup installs the IrnBru Isotope under `/opt/bru`. Homebrew retains its cask and companion tools. [Homebrew cask](https://formulae.brew.sh/cask/gcloud-cli)

Choose **Migrate credential tools and their credentials** to install and move accounts together. With **Migrate all Homebrew packages**, select `gcloud` and choose **Move Google Cloud accounts** on the account setup page. Close other gcloud processes first. After migration, run `/opt/bru/bin/gcloud auth list` and `/opt/bru/bin/gcloud projects list` with the default configuration directory.

The helper moves supported Google user OAuth records from `~/.config/gcloud/credentials.db` into its Keychain. It adds those accounts to the Isotope’s index, removes their cached access tokens and cleans matching SDK-generated account files under `legacy_credentials`. The active account and project settings carry over in the same directory. A different credential already in Keychain or a conflicting legacy file stops the move and preserves the source database records for retry.

Service-account and federation records, the separate `application_default_credentials.json` file and custom `CLOUDSDK_CONFIG` directories stay outside this migration. Companion tools that used a moved legacy credential will need their own authentication.

## What the signature covers

Google distributes this macOS SDK as an archive. Its `bin/gcloud` entry point is a shell script. The optional Python installer that SDK 592.0.0 downloads is signed by the Python Software Foundation. That signature identifies a general-purpose interpreter and establishes no relationship between a running script and the SDK.

This integration uses two pinned inputs, Google's arm64 SDK 592.0.0 and the standalone CPython 3.13.18 distribution used by the AV blueprint. The builder verifies both archive digests, removes the general-purpose Python and SDK launchers, adds the bootstrap and credential adapter, links the native entry point, signs the native code with Hardened Runtime and seals the bundle. The final artifact carries IrnBru's Developer ID. The builder registers a pre-run hook on the SDK dispatcher to exclude credential exports and runtime-management commands. The SDK’s OAuth and cloud command implementations remain upstream. [Source pins](../../Isotopes/gcloud/upstream.json) · [AV implementation used for the port](https://github.com/automic-vault/gcloud/tree/09e4814) · [AV custody decision](https://github.com/automic-vault/automic-vault/blob/6d64d5c4/docs/adr/0082-gcloud-isotope-custody.md)

The helper downloads the signed bundle from the pinned [GitHub release](../../Isotopes/gcloud/release.json) during installation. The Swift installer and helper compile in the archive digest, archive size and signed code hash for that build. After installation approval, the privileged installer checks the digest before unpacking, verifies the bundle signature and code hash, and publishes the complete generation under `/opt/bru/pkg/gcloud/<digest>/Gcloud.app`. It switches `/opt/bru/bin/gcloud` with a rename. The installer executes no SDK or Python installer scripts.

At startup the native executable checks its installed path, protected ownership and permissions, contained links and bundle signature. It starts Python in isolated mode with a fixed home and bootstrap. User site packages, Python startup hooks and bytecode writes are disabled. The dedicated XPC service authenticates the live native client, including the build's code hash, audit identity and installed path. The native client authenticates the helper. A copied bundle or invocation of a stock Python interpreter cannot obtain a protected credential through this service. [Native entry point](../../Isotopes/gcloud/isotope/main.cc) · [Helper](../../Sources/IrnBruHelper/OAuthService.swift)

## OAuth lifecycle

| Operation | What happens |
| --- | --- |
| Login | Google's normal browser flow obtains the user credential. The adapter checks the OAuth client, universe, token endpoints and serialized fields. The helper stores the approved refresh credential under an account-specific key in its private Keychain service using the configured sync and lock settings for new credentials. |
| Use | The helper compares the signed client's request with its live invocation and displays the resolved account and project. After approval, the credential goes to that gcloud process. Access tokens stay in memory. |
| Refresh | A rotated refresh credential requires a new approved write. The helper compares the previously loaded value before replacement. A failed rotation clears the new in-memory access token and aborts the operation. |
| Revoke | The execution gate controls use of the credential to contact Google's revoke endpoint. Local deletion requires approval and a match with the previously loaded credential. If Google has already revoked the session and local removal is denied, the local record may still be listed. |

The adapter intercepts the SDK's store, SQLite access-token cache, legacy credential writer and ADC export path. Helper failure, denial and a missing credential have distinct outcomes. The SDK can treat a confirmed missing credential as logged out. A denied request cannot retry against the stock on-disk store. ADC, service-account keys, federation, impersonation, custom auth endpoints, external token sources, component installation, companion tools, alpha/beta/preview surfaces, interactive mode, init, SDK meta tools and token-export commands are outside this implementation. Once the approved process receives a credential, its Google permissions remain those of the underlying OAuth grant. [Adapter](../../Isotopes/gcloud/isotope/av_store.py)

## Updates, removal and validation

Use `bru upgrade gcloud` after updating IrnBru to a build with a new candidate. The helper authorizes the active generation matching its own pin. Use `bru uninstall gcloud` to remove the public command and all installed gcloud versions. Uninstall preserves Keychain records. Revoke sessions before uninstalling if you want to remove the corresponding credentials.

Maintainers can build and check the integration from the repository root:

```sh
python3 Isotopes/gcloud/scripts/build.py
swift test --scratch-path Build/swift-debug
bash Tests/Integration/test-keychain.sh
bash Scripts/build-app.sh --stage
```

The Isotope builder runs the real SDK dispatcher and fixture-based credential-store tests on a fresh build. Dispatcher tests load Compute Engine, Cloud Storage, Cloud Run and Cloud Functions commands and verify that a denied Compute Engine request stops at the credential gate. It writes the signed archive to `Build/Isotopes/gcloud/gcloud.tgz` and reuses it when the source inputs match. To exercise a fresh signing run, move `Build/Isotopes/gcloud/inputs.json` aside before running the builder. The signed-archive Swift integration test exercises publication, stale installation, uninstall and reinstallation in a temporary package store. The Keychain probe uses a unique synthetic account to check helper access and rejection of unentitled executable identities.

Before releasing a new SDK or adapter, review the credential hooks and changes to the upstream command surface, build the signed app and exercise a disposable Google account on a Mac with the protected installation. Verify two-account selection, a successful and denied API read, refresh, revoke, helper absence and an upgrade. Check the isolated config directory for credential databases and legacy token files. Fixture tests cover refresh-token rotation deterministically. Browser login and Google's actual token service require a live acceptance run.

## Credential access levels

| Level | Examples |
| --- | --- |
| Read Only | Inspect projects, instances, buckets, or services. A numeric limit is supported on `projects list`. |
| Write Access | Enable services, start or stop an instance, delete a project, or revoke a login. |
| Secret Disclosure | Access a Secret Manager version or obtain cluster credentials. The packaged CLI separately blocks OAuth token export. |

Unclassified requests use **Unknown** and require review unless denied. If a command is denied, select the tool in IrnBru and expand the denied entry in **Authorization History** to see the reason and recovery steps. [Reviewed command forms](../../Sources/IrnBruAuthorization/CloudCommandPolicy.swift)
