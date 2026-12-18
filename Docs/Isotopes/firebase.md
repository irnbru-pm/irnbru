# Firebase CLI

| macOS packaging | Details |
| --- | --- |
| What IrnBru runs | An IrnBru-signed launcher, a private Node runtime and patched Firebase CLI code. |
| Upstream signature | Firebase’s 15.37.0 `firebase-tools-macos` standalone executable is an unsigned Intel Mach-O. The npm distribution supplies JavaScript. [Upstream artifact](https://github.com/firebase/firebase-tools/releases/tag/v15.37.0) |
| Why this integration | The patched store protects refresh tokens, additional accounts and pending remote-login verifiers. It also prevents the CLI from copying a managed refresh token into an ADC file for a child process. |

Install `firebase` in Packages. **Firebase CLI** in the sidebar shows the sign-in command and execution policy.

```sh
firebase login
firebase login:list
firebase projects:list
firebase logout
```

Use `firebase login --no-localhost` for a remote terminal. The upstream CLI also supports starting a noninteractive login on one invocation and completing it with `firebase login <authorizationCode>`. The pending code verifier stays in the protected record between invocations. Use `firebase login:add` and `firebase login:use` for additional Google accounts.

Firebase keeps the default account, tokens and additional accounts together. The helper owns the complete record, so the Credentials section shows “Authenticated ✓” when a login is saved. Run `firebase login:list` to see account names. Refresh and account changes compare the previous record before writing. Firebase preferences and per-directory account selection live separately in the managed CLI’s config store.

The packaged Node runtime starts the fixed Firebase entry point. Emulators and framework builds that need Application Default Credentials must obtain their own ADC. The managed CLI skips Firebase’s convenience export of a refresh token to an ADC file. Firebase sessions and gcloud sessions have separate policies and Keychain records. [Fork](https://github.com/irnbru-pm/firebase-tools/tree/irnbru) · [Firebase CLI](https://firebase.google.com/docs/cli) · [Build and verification](cloud-deployment-isotopes.md)

Saving or removing the shared Firebase login record ends temporary Firebase approvals for all accounts in that record. Denying the change leaves existing approvals intact. Saved rules remain in effect.

## Credential access levels

| Level | Examples |
| --- | --- |
| Read Only | List signed-in accounts, projects, apps, functions, or Hosting sites. |
| Write Access | Deploy functions or Hosting, manage sites and channels, or change a function secret. |
| Secret Disclosure | Read a secret version, export the authentication database, or issue a CI token. |

Unclassified requests use **Unknown** and require review unless denied. If a command is denied, select the tool in IrnBru and expand the denied entry in **Authorization History** to see the reason and recovery steps. [Reviewed command forms](../../Sources/IrnBruAuthorization/CloudCommandPolicy.swift)
