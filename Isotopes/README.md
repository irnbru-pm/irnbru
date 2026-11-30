# Isotope distribution

Each command has its own directory. For GitHub-hosted tools, `release.json` identifies the repository, release tag, asset, size and SHA-256 digest. The menu bar helper downloads the pinned asset on install or update and verifies cached downloads before reuse. The privileged installer verifies the payload and signature before making the command active.

| Command | Reviewed distribution |
| --- | --- |
| Azure CLI | [az/release.json](az/release.json) |
| Cloudflare CLI | [cf/release.json](cf/release.json) |
| DigitalOcean CLI | [doctl/release.json](doctl/release.json) |
| Firebase CLI | [firebase/release.json](firebase/release.json) |
| Fly CLI | [fly/release.json](fly/release.json) |
| Google Cloud CLI | [gcloud/release.json](gcloud/release.json) |
| GitHub CLI | [gh/release.json](gh/release.json) |
| Keyring | [keyring/release.json](keyring/release.json) |
| Railway CLI | [railway/release.json](railway/release.json) |
| Supabase CLI | [supabase/release.json](supabase/release.json) |
| Vercel CLI | [vercel/release.json](vercel/release.json) |
| AWS CLI | [Vendor file manifest](aws/manifest.json) |

The AWS installer assembles Amazon’s pinned distribution with IrnBru’s signed launcher stub. The app carries the stub and the file manifest. The gcloud release maintainer assembles the pinned Google SDK and CPython runtime using the [packaging recipe](gcloud/scripts/build.py), then publishes the signed archive to [irnbru-pm/gcloud](https://github.com/irnbru-pm/gcloud).

To adopt a new signed bundle, review the published asset and manifest, update the command’s release pin, and run `python3 Scripts/internal/isotope-catalog.py`. For gh, run `Isotopes/gh/prepare.py` to verify the standalone executable and refresh its Swift catalog. Source development and signing happen in independent maintenance checkouts. [Release workflow](../Docs/Isotopes/isotope-builder.md)
