# Vercel CLI

| macOS packaging | Details |
| --- | --- |
| What IrnBru runs | An IrnBru-signed Node bundle built from the Vercel CLI 58.4.4 fork. Both `vercel` and `vc` use this bundle. |
| Upstream signature | The pinned CLI uses the JavaScript distribution. Vercel also publishes a native Apple Silicon executable. Version 66.6.0 of `@vercel/vc-native-darwin-arm64` verifies as Developer ID Application: Vercel, Inc (team `JW6Y669B67`). [Native package](https://www.npmjs.com/package/@vercel/vc-native-darwin-arm64/v/66.6.0) |
| Why this integration | The vendor signature establishes who built the native CLI. IrnBru needs the shared auth store to ask its helper before reading, refreshing or deleting the session. The fork supplies that adapter and seals it with the dispatcher. |

Install `vercel` in Packages, open **Vercel CLI** in the sidebar, then run the command shown under Credentials.

```sh
vercel login
vercel whoami
vercel logout
```

Login displays Vercel’s device verification URL and code. Complete the browser flow and return to the same terminal. Vercel polls for the result. The `vc` alias points to the same signed installation. An existing project or deployment is optional.

The fork patches the shared `@vercel/cli-auth` store. Login, token refresh and logout operate on the helper’s Keychain record. Each global config directory has its own record, identified by a hash of its auth config path. Existing unmanaged credentials require a fresh login. Explicit `--token` and `VERCEL_TOKEN` invocations use the caller’s credential. Saved sessions require the official Vercel API URL.

The signed launcher runs the bundled Node interpreter with a fixed copy of the CLI entry point. IrnBru handles package updates. The release builder follows stable `vercel@X.Y.Z` tags in the upstream monorepo. Other packages in the monorepo have independent release numbers. The current pin is 58.4.4, behind the npm distribution.

Review the launcher and operation on the sidebar. [Fork](https://github.com/irnbru-pm/vercel/tree/irnbru) · [Vercel CLI](https://vercel.com/docs/cli) · [Build and verification](cloud-deployment-isotopes.md)

Saving or deleting a Vercel login ends temporary approvals for that global configuration directory. Other directories keep their approvals. Denying the change leaves existing approvals intact. Saved rules remain in effect.

## Credential access levels

| Level | Examples |
| --- | --- |
| Read Only | Identity, projects and deployment metadata, such as `vercel whoami`. |
| Write Access | Deploy, promote, roll back, or remove a deployment. |
| Secret Disclosure | List or pull environment values, create a personal token, or retrieve a project token. |

Unclassified requests use **Unknown** and require review unless denied. If a command is denied, select the tool in IrnBru and expand the denied entry in **Authorization History** to see the reason and recovery steps. [Reviewed command forms](../../Sources/IrnBruAuthorization/CloudCommandPolicy.swift)
