# Azure CLI and DigitalOcean CLI

| macOS packaging and login | Azure | DigitalOcean |
| --- | --- | --- |
| What IrnBru runs | IrnBru-signed SDK bundle with private CPython and a patched MSAL cache | IrnBru-signed launcher and patched Go worker |
| Upstream signature | In Microsoft's 2.93.0 arm64 archive, `az` is a Bash script. The native MSAL runtime library carries Microsoft's Developer ID Application signature (team `UBF8T346G9`). [Azure artifacts](https://github.com/Azure/azure-cli/releases/tag/azure-cli-2.93.0) | The `doctl` executable in DigitalOcean's 2.9.0 Darwin arm64 archive has an ad hoc signature, with no Developer ID team. [doctl artifacts](https://github.com/digitalocean/doctl/releases/tag/v2.9.0) |
| Why this integration | The library signature covers MSAL's native component. A sealed CLI and patched cache let the helper verify the caller and approve access to the AzureCloud session. | The worker must broker context selection, access-token reads and rotating refresh tokens while retaining doctl's normal command dispatcher. |
| Browser login | `az login` | `doctl auth login` |
| First authenticated read | `az group list` | `doctl account get` |
| Credential selected | The AzureCloud MSAL user cache, including all signed-in tenants and accounts | One named context, or `default` |
| Account selection | `az account set --subscription …` selects the subscription for the command | `doctl auth login --context work` enrolls a context. `doctl auth switch --context work` selects it |
| Local removal | `az logout` for the selected user or `az account clear` for all | `doctl auth remove --context work` |

Install either tool from Packages or with `bru install azure-cli` and `bru install doctl`. Start the IrnBru helper, then use the provider’s ordinary login from your terminal.

Onboarding can [import the AzureCloud user cache or default doctl context](sign-out.md). For a named DigitalOcean context, use `doctl auth login --context NAME`. For a new Azure login without a subscription, use `az login --allow-no-subscriptions`.

The Azure CLI and doctl sidebar pages use the same launcher policies and approval windows as AWS and GitHub. Selecting a subscription guides the Azure command. The worker still receives the entire AzureCloud user cache. DigitalOcean receives the access token and any refresh token for the requested context. An authorized command can renew an existing session automatically. Adding an Azure cache entry, changing permissions, replacing a personal token or deleting a login requires review. Denying a refreshed credential write can require a fresh login if the provider already rotated its refresh token.

Saving or removing the shared AzureCloud cache ends temporary Azure approvals across the accounts and tenants in that cache. Denying the change leaves existing approvals intact. Saved rules remain in effect.

For doctl, saving or removing a login ends temporary approvals for that context. This includes a successful refresh save. Denying the change leaves the approvals intact. Other contexts and saved rules are unaffected.

| Level | Azure CLI | doctl |
| --- | --- | --- |
| Read Only | List subscriptions, resource groups, VMs, or clusters. | List droplets and clusters, or inspect a selected resource. |
| Write Access | Create or delete a resource group, or start or stop a VM. | Create or delete a droplet or cluster, or upgrade a cluster. |
| Secret Disclosure | Obtain an access token, Key Vault secret, storage account key, or cluster credentials. | Return a token, database connection details, registry credentials, or kubeconfig. |

Unclassified requests use **Unknown**. If a command is denied, select the tool in IrnBru and expand the denied entry in **Authorization History** to see the reason and recovery steps. [Reviewed command forms](../../Sources/IrnBruAuthorization/CloudCommandPolicy.swift)

Help and local operations that do not touch protected credentials can run without the helper. Explicit DigitalOcean tokens supplied by the caller remain under that caller’s control.

## Package and storage boundaries

**Azure CLI 2.93.0.** The macOS distribution supplies Microsoft’s CLI modules and dependencies. IrnBru bundles CPython 3.14.10, runs Python in isolated mode and seals the resources and native libraries in a signed app. The fork retains Azure’s dispatcher and replaces the Azure identity module’s MSAL user token cache with an in-memory cache whose mutations are committed through the helper. Failed commits restore the worker’s previous cache. The HTTP cache stays in memory. Extension installation, self-upgrade, custom clouds, managed-identity login, service-principal login and password login are outside this integration. Subscription metadata lives in `~/.azure-irnbru`. [Azure source](https://github.com/Azure/azure-cli/tree/51552fd56854d33f646a031bbbf024cf1fbc4d42) · [Azure adapter](https://github.com/irnbru-pm/azure-cli/tree/8237b244b9fb9df475698d5edbad456bc7842842/isotope)

**Azure command lookup.** IrnBru enables `AZURE_CORE_USE_COMMAND_INDEX` so Azure can look up the module for a command in the index shipped with its SDK. Disabling the index made even `az version` load command modules across the CLI. The managed CLI uses the public cloud’s `latest` profile and ships without user extensions, so the index sealed alongside those modules describes the installed command set. Azure normally supplements its packaged indexes with per-user JSON files. IrnBru keeps all four local command, help and extension index stores in memory for the lifetime of the process. Files in `~/.azure-irnbru` therefore cannot override the packaged mappings through those stores. Subscription metadata continues to use that directory.

**doctl 2.9.0.** AV’s signed-target design covered an earlier personal-token workflow. This release also has browser OAuth and rotating refresh tokens. IrnBru builds the pinned Go source with a patch at token selection, save, refresh and removal. The ordinary Cobra dispatcher handles the commands. The managed YAML file under `~/Library/Application Support/IrnBru/doctl` holds settings and context names. Managed sessions require DigitalOcean’s API, its OAuth issuer and client, and disabled HTTP tracing. [Upstream source](https://github.com/digitalocean/doctl/tree/22e66844461ed820be86fe779e37e4a3f8b36400) · [Patched commands](https://github.com/irnbru-pm/doctl/tree/012d9b837cb20242b07e3e4638c4d97258cac45a/commands)

Existing vendor logins remain in their original stores. Enrollment in this release uses a fresh login. Once you verify the account in IrnBru, use the original CLI if you want to remove its local session.

The installer checks the archive digest, bundle signature and code hash before publishing the executable under `/opt/bru/bin`. The launcher starts only the bundled worker. A private socket carries credential requests to the launcher. The helper checks the live caller, command, active signed generation and policy, then uses its own Keychain service for each tool. A write must match the previously read value. Each serialized credential record is limited to 64 KiB. Updates arrive through the managed package catalog. [Azure release](../../Isotopes/az/release.json) · [DigitalOcean release](../../Isotopes/doctl/release.json)

## Verification

The Swift installation fixture exercises publication, conflicting publication, removal and reinstallation in a temporary prefix. The worker tests use temporary home directories and a synthetic broker. They cover named DigitalOcean token use, deletion and denial, Azure command dispatch, denial before device login and cache clearing. The doctl fixture runs the upstream login and refresh handlers with a synthetic OAuth response, checks that both rotated tokens go to the broker, and inspects the resulting YAML for credential bytes. The MSAL fixture exercises a multi-entry addition, reload and rejection of a stale writer using the packaged library. [Azure worker tests](https://github.com/irnbru-pm/azure-cli/tree/8237b244b9fb9df475698d5edbad456bc7842842/isotope/test_dispatch.py) · [DigitalOcean worker tests](https://github.com/irnbru-pm/doctl/tree/012d9b837cb20242b07e3e4638c4d97258cac45a/isotope/test_dispatch.py) · [Installation tests](../../Tests/IrnBruInstallationTests/StoreTests.swift)

For installed-product acceptance, sign in to each provider with a disposable account, deny then approve the first authenticated read, switch subscriptions or contexts, exercise refresh, and remove the test session. A fresh Azure account can have an empty group list. DigitalOcean account lookup does not require provisioning a Droplet. These checks need real provider sessions and a running, mutually authenticated helper.
