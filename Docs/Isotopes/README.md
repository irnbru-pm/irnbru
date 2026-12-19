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
