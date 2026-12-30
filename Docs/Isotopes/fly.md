# flyctl

| macOS packaging | Details |
| --- | --- |
| What IrnBru runs | An IrnBru-signed launcher and patched flyctl worker, available as both `fly` and `flyctl`. |
| Upstream signature | Fly.io’s 0.5.16 Apple Silicon executable in `flyctl_0.5.16_macOS_arm64.tar.gz` has an ad hoc signature, with no Developer ID team. [Upstream artifact](https://github.com/superfly/flyctl/releases/tag/v0.5.16) |
| Why this integration | The worker keeps Fly’s account login flow and sends session reads, refreshes and removal to the helper. A signed stock executable alone would still use Fly’s own credential storage. |

Install with `bru install flyctl`. Both `flyctl` and `fly` run the signed Fly.io CLI. Sign in through the browser with your Fly account. You can sign in and list apps before creating your first app.

```sh
flyctl auth login
flyctl auth whoami
flyctl apps list
flyctl status -a my-app
flyctl auth logout
```

## Where the session goes

Fly issues its normal login session with the account's permissions. The signed worker sends it to IrnBru’s helper, which requests approval and saves it under `FLY_ACCESS_TOKEN` in its private Keychain group. Reads, refresh writes, login replacements and logout deletion use the same broker. The helper checks the live launcher, arguments, working directory, installed generation and current credential before completing a pending approval. A denied or failed read ends the command. Logout uses Fly’s upstream revocation flow, followed by a separately approved local removal. A local denial after successful remote revocation can leave a revoked session in Keychain.

During migration, IrnBru saves the account token in Keychain and copies only the original `last_login` timestamp to `~/.fly/irnbru/config.yml`. Fly checks that date against its 30-day session limit. Migration does not extend the session. If the timestamp is missing or invalid, sign in again with `fly auth login`. IrnBru keeps the original login if it cannot verify the managed timestamp.

The worker runs in the caller’s working directory, so Fly can resolve the project’s `fly.toml`. Its own configuration lives in `~/.fly/irnbru`. Signing in through the managed binary leaves the stock CLI’s configuration and any existing login under `~/.fly` alone. A caller-supplied `FLY_API_TOKEN`, `FLY_ACCESS_TOKEN`, or `--access-token` uses upstream token precedence for service commands and skips the managed session. To remove an app-scoped IrnBru entry, use `flyctl auth forget --app APP`.

## Execution control

Open **flyctl** in the sidebar to configure launcher rules and review requests. Fly’s dispatcher resolves the command. Help, version, browser login startup and local operations such as shell completion run without releasing the saved login. Approval releases the session to this invocation with its Fly permissions. Read classification controls local approval and does not alter the token at Fly.

The native launcher verifies the signed bundle, starts its bundled worker with a controlled environment, and authenticates the helper. The broker descriptor closes across exec. The worker keeps the managed session out of flyctl’s background agent, filesystem token cache and diagnostic log. Commands that need independently authenticated agent networking may need additional setup. Package updates go through IrnBru.

## Implementation and verification

The package builds Fly’s own command tree at v0.5.16. The macOS Isotope build enables the credential adapter. An ordinary build of the fork keeps upstream token storage. The predecessor’s live test established that adding a single-app read caveat broke Fly’s GraphQL status lookup. This build preserves the issued session and uses upstream GraphQL and Machines clients for status. [IrnBru fork](https://github.com/irnbru-pm/flyctl/tree/a574349ef14ceeb64471bf8d1bc5fc0c4dc42d70) · [AV’s flyctl wrapper and boundary fixtures](https://github.com/automic-vault/automic-vault/blob/6d64d5c4/src/isotopes/hardeners/env_wrapper.rs) · [AV’s credential migration](https://github.com/automic-vault/automic-vault/blob/6d64d5c4/src/isotopes/hardeners/migrations/flyctl.rs)

The [release pin](../../Isotopes/fly/release.json) sets the minimum supported release. Use `swift test --scratch-path Build/swift-debug` for helper policy and installation checks. Live acceptance of a new generation requires installing the matching helper and CLI, signing in through Fly, exercising Allow and Deny, and logging out.

## Credential access levels

Fly uses one login across apps. A saved write rule or a timed write approval can cover a deploy to another app under the same login. Use **Allow Once** to review each deploy separately. A timed secret disclosure requires matching command arguments, so changing an explicit `--app` value prompts again. An app selected implicitly through `fly.toml` has no separate grant boundary.

Saving the login, including a token refresh, or removing it ends temporary Fly approvals. Denying the change leaves existing approvals in place. Saved launcher rules remain in effect.

| Level | Examples |
| --- | --- |
| Read Only | Inspect the current user, apps, machines, regions, or app status. |
| Write Access | Deploy, scale, manage machines, or change app secrets. |
| Secret Disclosure | Print the login token or create a reviewed app or organization token. |

Unclassified requests use **Unknown** and require review unless denied. If a command is denied, select the tool in IrnBru and expand the denied entry in **Authorization History** to see the reason and recovery steps. [Reviewed command forms](../../Sources/IrnBruAuthorization/CloudCommandPolicy.swift)
