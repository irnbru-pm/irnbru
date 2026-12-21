# Isotope guides

Each guide describes how to sign in, which credential operations IrnBru mediates, and what access the CLI receives after approval.

| Tool | Guide |
| --- | --- |
| AWS CLI | [Profiles, roles and temporary credentials](aws.md) · [IAM Identity Center](aws-sso.md) |
| Azure CLI and DigitalOcean CLI | [Azure subscriptions and DigitalOcean contexts](azure-and-digitalocean.md) |
| Cloudflare CLI | [Account and zone access](cf.md) |
| Firebase CLI | [Firebase login](firebase.md) |
| Fly CLI | [Fly authentication](fly.md) |
| GitHub CLI | [GitHub tokens and disclosure](gh.md) |
| Google Cloud CLI | [Accounts, projects and migration](gcloud.md) |
| Keyring | [Entry retrieval and changes](keyring.md) |
| Railway CLI | [Railway login](railway.md) |
| PostHog CLI | [Project logins and command approvals](hog.md) |
| Supabase CLI | [Supabase login](supabase.md) |
| Vercel CLI | [Vercel login](vercel.md) |

Maintainers can find the current release pins in the [distribution inventory](../../Isotopes/README.md), the signing and publication procedure in [release maintenance](isotope-builder.md), and the worker checks in [deployment CLI verification](cloud-deployment-isotopes.md).

## One approval per sign-in or sign-out

With **Remember matching approvals** enabled, IrnBru can ask once for a
recognized authentication command. Review the profile or account on the
card. **Sign In** lets that command read the current login and save a
replacement. **Sign Out** lets it read and remove that login. A provider
may also revoke the credential remotely. Google Cloud's **Revoke** covers
both the revocation request and local removal.

| CLI | Sign in | Sign out |
| --- | --- | --- |
| DigitalOcean | `doctl auth login`, `doctl auth init` | `doctl auth remove --context work` |
| Google Cloud | `gcloud auth login` | `gcloud auth revoke ACCOUNT` |
| Cloudflare | `cf auth login`, `cf auth create NAME` | `cf auth logout`, `cf auth delete NAME` |
| Railway | `railway login` | `railway logout` |
| Supabase | `supabase login` | `supabase logout` |
| Vercel | `vercel login` | `vercel logout` |

Approval covers one running command and one credential change for up to
five minutes. Railway can reread the exact login it just saved while that
command finishes. It gets one check of the empty slot after logout.
You can end the approval from the menu bar. Changes already made remain
in effect.

A different profile, a changed credential or unsupported flags can require
another decision. Bulk operations get no combined approval. See the
[GitHub guide](gh.md#what-approval-covers) for its multi-record workflow.

## When a session expires

If you authorize a command such as `railway whoami`, the CLI may need to
renew its login to finish. IrnBru saves a recognized renewal automatically
and records **Session renewal** in history. This works with a saved rule or
a one-time approval. Every credential exchange still goes through IrnBru.

An explicit command such as `gh auth refresh` asks for approval. A new login,
an unexpected account or scope change, a deletion or an unrecognized save
also needs review. See the [per-tool limits](../Planning/isotope-auth-approvals.md#internal-renewal).
