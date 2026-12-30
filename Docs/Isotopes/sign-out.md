# Migrate credentials

After package installation, **Migrate Credentials** lists the hardened tools IrnBru installed. Select the tools you want to import. The helper asks for approval for each tool. **Skip** leaves your existing logins alone.

| Tool | What you can bring along |
| --- | --- |
| Azure CLI | The complete public cloud CLI user cache with matching subscription selections. A single tenant without subscriptions can use a tenant-level account. Service principals, mixed clouds and other applications’ caches stay separate. |
| Cloudflare CLI | A default plaintext OAuth record in `~/Library/Preferences/cloudflare/config/default.json`. Encrypted and named profiles require sign-in. |
| DigitalOcean CLI | The default doctl personal token or OAuth access and refresh pair in the standard macOS config. Named contexts stay in place. |
| PostHog CLI | A single US or EU Cloud project with a project-specific Keychain item. Multiple projects, custom hosts, file-backed logins and legacy host-wide entries require sign-in. |
| AWS CLI | Long-lived key pairs from the standard AWS config and credentials files. Import a [named SSO session](aws-sso.md) from the AWS CLI cache or sign in on first use. Renew console sessions separately. |
| GitHub CLI | Accounts configured in `hosts.yml`. macOS may ask for permission to read GitHub CLI’s Keychain items. Cleanup removes matching local Keychain items and plaintext tokens after verification. |
| Google Cloud CLI | Supported user logins in the default CLI database. Service accounts and application default credentials are separate. |
| Fly | The account token from `~/.fly/config.yml`. Cleanup keeps other Fly settings. Separate deploy tokens stay where they are. |
| Railway | The production account from `~/.railway/config.json`, including refresh credentials when present. IrnBru copies project links only if its own settings file is absent. Cleanup keeps your project links and other settings. |
| Firebase | The default account and additional accounts in `~/.config/configstore/firebase-tools.json` move together. Existing managed project preferences take priority. Google application default credentials stay separate. |
| Supabase | The default Supabase CLI Keychain login and matching `~/.supabase/access-token` file. Conflicting tokens stop the import. Project passwords stay in place. |
| Vercel | The login in `~/Library/Application Support/com.vercel.cli/auth.json`. Other configuration directories and team settings stay in place. |

For an encrypted Cloudflare profile or another unsupported login, choose **Sign In…** when available. Terminal opens the managed tool. Finish there or press Control-C to cancel. You can continue onboarding either way. The ⓘ button lists the command under `/opt/bru/bin`. Keyring entries can be added individually in IrnBru.

IrnBru reads back the protected copy before offering to remove matching local copies. **Keep Originals** is the default. Removing local credentials may interrupt other apps. If an import stops, check the reported tool and retry. Earlier accounts may already have been copied. IrnBru leaves conflicting Keychain entries untouched.

**Review cleanup** means the import succeeded and local credentials remain or a check was incomplete. Select ⓘ for details. IrnBru checks the original stores for each imported tool. It does not search your whole Mac or backups.

Google Cloud cleanup also masks recognizable access, refresh and ID tokens in local SDK logs, including older logins. Other log text stays in place. IrnBru flags linked, unreadable and oversized logs for manual review. AWS asks separately before removing a duplicate client registration and keeps shared registrations.

Verification checks local storage. Confirm that you can still use the account with the provider. If a key may have leaked, rotate it with the provider.

## Signing out separately

Signing out of an old tool may revoke the same login you imported into IrnBru. Onboarding never runs the commands below. Check the original tool’s version and account before deciding whether to sign out.

| Original client | Sign-out scope and follow-up |
| --- | --- |
| [GitHub CLI](https://cli.github.com/manual/gh_auth_logout) | `gh auth logout` operates on the selected account. Since [2.106.0](https://github.com/cli/cli/releases/tag/v2.106.0), the default attempts to revoke recognized GitHub CLI OAuth tokens. Copies of that token stop working on other devices. Older releases only remove local access. Revoke [personal access tokens](https://github.com/settings/tokens) separately. Sign back in with `gh auth login`. |
| [AWS CLI v2](https://docs.aws.amazon.com/cli/latest/reference/sso/logout.html) | `aws sso logout` clears cached SSO access and temporary credentials across **all profiles**. It does not rotate long-lived keys. Review and deactivate or rotate them in [IAM](https://console.aws.amazon.com/iam/home#/security_credentials). Restore each session with `aws sso login --profile NAME`. |
| [Google Cloud CLI](https://docs.cloud.google.com/sdk/gcloud/reference/auth/revoke) | `gcloud auth revoke` targets the active account. For a user it requests server revocation. For a service account it clears local credentials only. Disable exposed service-account keys in IAM. Review other accounts with `gcloud auth list` and handle application default credentials separately. Restore user access with `gcloud auth login`. |
| [Azure CLI](https://learn.microsoft.com/en-us/cli/azure/reference-index#az-logout) | `az logout` signs out the active account. Repeat for other accounts. Rotate service principal secrets in Microsoft Entra. |
| [DigitalOcean](https://docs.digitalocean.com/reference/doctl/reference/auth/remove/) | Manual. Run `doctl auth list`, then `doctl auth remove --context NAME` for each chosen context. Revoke exposed tokens in DigitalOcean. |
| [Cloudflare](https://developers.cloudflare.com/cf/get-started/) | Use the original `cloudflare auth logout` for the default profile. Review named profiles separately with `--profile`. The name `cf` alone is ambiguous. |
| [Firebase](https://firebase.google.com/docs/cli/), [Railway](https://docs.railway.com/cli/logout), [Supabase](https://supabase.com/docs/reference/cli/supabase-logout), [Vercel](https://vercel.com/docs/cli/logout) | Each client’s `logout` handles its saved login. Check linked accounts and independently issued tokens with the provider. |
| [Fly](https://fly.io/docs/flyctl/auth-logout/) | `flyctl auth logout` signs out the current session. Other uses of that session may be affected. Review separate deploy tokens. |
| Keyring | Manual. No single provider owns all entries. Review each service and rotate exposed credentials there. |
