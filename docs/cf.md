# Cloudflare CLI

Install the managed Cloudflare CLI with `bru install cf`. Both `cf` and `cloudflare` run the same signed executable. IrnBru checks for existing commands before publishing either name. The **Cloudflare CLI** sidebar page shows enrolled profiles and the same Verified Launcher controls as the other managed tools.

```sh
cf auth login --profile Work
cf zones list --profile Work
cf auth logout --profile Work
```

Open the printed Cloudflare verification URL to authorize the device. Omit `--profile` to use the default profile. Enroll existing accounts by signing in again. Select account and zone IDs explicitly for commands that require them. Use `cf --help` to see the packaged commands or append `--dry-run` to preview a generated API request.

## What the helper approves

Cloudflare’s OAuth library handles sign-in, renewal and revocation. A storage adapter sends credential operations through the signed launcher to the IrnBru helper. The helper authenticates the live launcher, verifies its installed generation and binds the request to the command, profile, account and zone. It stores OAuth records in a dedicated Keychain service. It checks the prior record again before writing a refreshed token or deleting a profile.

The ordinary approval card shows the verified operation and destination. Bare `cf zones list` and `cf accounts list` qualify for read-only policy. Other invocations currently use the Unknown policy, including commands with extra options. Save and delete go through the credential mutation gate.

## Release and validation

The first Apple Silicon release packages 2,733 generated API commands from Cloudflare CLI 1.0.0-rc.4, plus upstream device OAuth, in a signed bundle with a private Node runtime. The launcher verifies the sealed dispatcher, drops inherited configuration and starts Node with restricted filesystem and subprocess access. Project-local CLI delegation, project configuration, builds, raw transfers and directory profile bindings are outside this release. API and OAuth transports fix their destinations and reject redirects.

The app pins the published archive and checks the signer's team, identifier and code hash before activation. Package tests cover signed archive extraction, alias collisions, hostile project settings, helper absence and modified code. Fixture tests exercise two profiles, OAuth login, API read, refresh, denial and logout. Live Cloudflare sign-in remains to be verified on a deployed app. [Release and manifest](https://github.com/irnbru-pm/cf/releases/tag/v1.0.0-rc.4-irnbru.1) · [Fork and build instructions](https://github.com/irnbru-pm/cf/blob/irnbru/IRNBRU.md)
