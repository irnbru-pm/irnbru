# Cloudflare CLI

| macOS packaging | Details |
| --- | --- |
| What IrnBru runs | An IrnBru-signed Cloudflare CLI Isotope with a sealed dispatcher and private Node runtime. |
| Upstream signature | Cloudflare distributes `cf@1.0.0-rc.4` through npm. Both executable names select a JavaScript entry point started by Node on the user’s PATH. That entry point has no Cloudflare Developer ID executable identity. [Upstream entry point](https://github.com/cloudflare/cf/blob/cf%401.0.0-rc.4/packages/cli/bin/cf) |
| Why this integration | The stock entry point can delegate to a project-local CLI. The Isotope fixes the dispatcher and routes profile lookup, refresh and logout through the helper before a managed credential can be used. |

Install the managed Cloudflare CLI with `bru install cloudflare-cli`. Both `cf` and `cloudflare` run the same signed executable. The Isotope conflicts with Homebrew’s `cf` timestamp formatter because both publish `cf`. Uninstall one before installing the other. The **Cloudflare CLI** sidebar page shows enrolled profiles and the same Verified Launcher controls as the other managed tools.

```sh
cf auth login --profile Work
cf zones list --profile Work
cf auth logout --profile Work
```

Open the printed Cloudflare verification URL to authorize the device. Omit `--profile` to use the default profile. Onboarding can [import a default plaintext OAuth record](sign-out.md). Choose **Sign In…** for an encrypted profile. Select account and zone IDs explicitly for commands that require them. Use `cf --help` to see the packaged commands or append `--dry-run` to preview a generated API request.

## What the helper approves

Cloudflare’s OAuth library handles sign-in, renewal and revocation. A storage adapter sends credential operations through the signed launcher to the IrnBru helper. The helper authenticates the live launcher, verifies its installed generation and binds the request to the command, profile, account and zone. It stores OAuth records in a dedicated Keychain service. It checks the prior record again before writing a refreshed token or deleting a profile.

The ordinary approval card shows the verified operation and destination. Save and delete go through the credential mutation gate.

## Release and validation

The first Apple Silicon release packages 2,733 generated API commands from Cloudflare CLI 1.0.0-rc.4, plus upstream device OAuth, in a signed bundle with a private Node runtime. The launcher verifies the sealed dispatcher, drops inherited configuration and starts Node with restricted filesystem and subprocess access. Project-local CLI delegation, project configuration, builds, raw transfers and directory profile bindings are outside this release. API and OAuth transports fix their destinations and reject redirects.

The installer verifies the reviewed archive and checks the signer's team, identifier and code hash before activation. Package tests cover signed archive extraction, alias collisions, hostile project settings, helper absence and modified code. Fixture tests exercise two profiles, OAuth login, API read, refresh, denial and logout. Live Cloudflare sign-in remains to be verified on a deployed app. [Release and manifest](https://github.com/irnbru-pm/cf/releases/tag/v1.0.0-rc.4-irnbru.1) · [Fork and build instructions](https://github.com/irnbru-pm/cf/blob/irnbru/IRNBRU.md)

Saving or deleting a Cloudflare login ends temporary approvals for that profile across its accounts and zones. Other profiles keep their approvals. Denying the change leaves existing approvals intact. Saved rules remain in effect.

## Credential access levels

| Level | Examples |
| --- | --- |
| Read Only | Inspect accounts, zones, or DNS records. |
| Write Access | Create or delete a zone, delete a DNS record, or revoke an account token. |
| Secret Disclosure | Create or rotate an account token. |

Unclassified requests use **Unknown** and require review unless denied. If a command is denied, select the tool in IrnBru and expand the denied entry in **Authorization History** to see the reason and recovery steps. [Reviewed command forms](../../Sources/IrnBruAuthorization/CloudCommandPolicy.swift)
