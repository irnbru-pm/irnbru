# Railway CLI

Install `railway` in Packages. Open **Railway CLI** in the sidebar to view its credentials and execution policy.

```sh
railway login
railway whoami
railway logout
```

Use Railway’s browser login from your Mac, or `railway login --browserless` for its pairing-code flow. You can verify the login before creating or linking a service.

The signed Rust worker loads its user credential from the helper. Login, refresh and logout update the same `default` Keychain record. Config reload after Railway’s refresh lock obtains the current record again. The managed CLI writes ordinary preferences under `~/.railway-irnbru/` and strips user credentials from disk writes. An existing unmanaged Railway login requires a new sign-in. The launcher forwards caller-supplied `RAILWAY_TOKEN` and `RAILWAY_API_TOKEN`.

The exact `railway whoami` invocation is Read Only. The bare `railway variables` command is Secret Disclosure. Other command shapes use Unknown until classified. Project processes launched by Railway do not inherit its credential channel. [Fork](https://github.com/irnbru-pm/railway-cli/tree/irnbru) · [Railway CLI](https://docs.railway.com/cli) · [Build and verification](cloud-deployment-isotopes.md)
