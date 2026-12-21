# Sign out before migrating

In the onboarding wizard, select the packages or hardened tools you want to migrate. **Sign Out Before Migrating** appears before installation or Homebrew cleanup when your selection includes a supported CLI.

If you omit a supported tool or skip migration, IrnBru checks for saved logins in local CLI configuration and credential files. When it finds one, you can add the tool to your selection or choose **Skip Anyway**. This check runs locally without launching the CLI, querying Keychain or contacting the provider. It can miss custom configurations and Keychain-only logins, and saved credentials may have expired.

Only selected tools appear in the sign-out review, even if IrnBru detects other clients. Make sure you can sign in again. IrnBru resolves the original executable paths for the commands it shows. If the path or account is unexpected, leave it unchecked. For custom configurations, check the original CLI in your usual shell.

- Select tools individually. **Copy Commands** copies the displayed commands. Inspect them and run them in your shell. IrnBru cannot see their results.
- **Run in Terminal** opens a temporary command file in Terminal. Respond to each tool’s prompts there. IrnBru receives only completion markers. A zero exit code does not prove revocation. Check for warnings and confirm with the provider.
- **Stop Remaining** stops the queue after the current command. Cancel the active prompt in Terminal if needed. **Stop Tracking** leaves any active process alone. Failed and interrupted commands remain selected for retry.
- **Skip** continues migration without running commands. Back returns to migration choices. A missing original CLI requires manual review.

After migration, open a new terminal, run `/opt/bru/bin/bru doctor`, and sign in again using the tools under `/opt/bru/bin`. Repeat for additional accounts, profiles and hosts.

## What each command covers

These are the stock commands reviewed in December 2026. IrnBru does not execute an unknown original client to identify its version. Check that client’s help if its behavior differs. Rotate or revoke credentials you suspect have been copied, including separate environment, CI and deployment tokens.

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
