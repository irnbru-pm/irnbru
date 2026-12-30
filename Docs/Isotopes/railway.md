# Railway CLI

| macOS packaging | Details |
| --- | --- |
| What IrnBru runs | An IrnBru-signed launcher and patched Rust worker. |
| Upstream signature | Railway’s 5.75.0 Apple Silicon executable in `railway-v5.75.0-aarch64-apple-darwin.tar.gz` has an ad hoc signature, with no Developer ID team. [Upstream artifact](https://github.com/railwayapp/cli/releases/tag/v5.75.0) |
| Why this integration | Upstream stores the user credential in its config. The fork separates preferences from OAuth tokens and puts login, refresh and logout under helper control. |

Install `railway` in Packages. Open **Railway CLI** in the sidebar to view its credentials and execution policy.

```sh
railway login
railway whoami
railway logout
```

Use Railway’s browser login from your Mac, or `railway login --browserless` for its pairing-code flow. You can verify the login before creating or linking a service.

The signed Rust worker loads its user credential from the helper. Login, refresh and logout update the same `default` Keychain record. Config reload after Railway’s refresh lock obtains the current record again. The managed CLI writes ordinary preferences under `~/.railway-irnbru/` and strips user credentials from disk writes. You can [import the production login](sign-out.md) during onboarding. The launcher forwards caller-supplied `RAILWAY_TOKEN` and `RAILWAY_API_TOKEN`.

Project processes launched by Railway do not inherit its credential channel. [Fork](https://github.com/irnbru-pm/railway-cli/tree/irnbru) · [Railway CLI](https://docs.railway.com/cli) · [Build and verification](cloud-deployment-isotopes.md)

The managed launcher uses Railway’s production API. It does not forward `RAILWAY_ENV` to select a staging or development API host. You can still select a deployment environment within a project.

An authorized `railway whoami` can renew an expired OAuth session without
a separate save prompt. With **Remember matching approvals** enabled,
a reviewed `railway login` can reread the login it saved while the same
command finishes. A second change still needs review.

## Credential access levels

Saved rules and temporary read or write approvals can cover different projects and deployment environments under one login. Choose **Allow Once** to review each request individually. A temporary disclosure approval requires matching command arguments. Changing an explicit environment flag or child command triggers a new review. Project links stored in local configuration do not create a separate grant boundary.

A successful login save, token refresh save or logout deletion ends temporary Railway grants. Denying the change preserves them. Saved launcher rules remain in effect.

| Level | Examples |
| --- | --- |
| Read Only | Inspect identity, project status, deployment lists, and usage. |
| Write Access | Deploy a template, restart a service, link a project, or set or delete a variable. The Automic Vault service and volume boundaries also cover service status and service or volume lists. |
| Secret Disclosure | List variable values or pass the project environment to a shell or child command such as `railway run npm test`. |

Unclassified requests use **Unknown** and require review unless denied. If a command is denied, select the tool in IrnBru and expand the denied entry in **Authorization History** to see the reason and recovery steps. [Reviewed command forms](../../Sources/IrnBruAuthorization/CloudCommandPolicy.swift)
