# Isotope distribution

The app and `bru` use the same helper to check each supported repository’s latest stable release. Use Packages or `bru outdated` to check installed tools. Run `bru upgrade doctl`, for example, to take a compatible update without replacing IrnBru. A higher `+bru.N` revision can carry a security fix even when the upstream version is unchanged. Review the version and SHA-256 before approving. Installation grants no credential access.

## How release selection works

New releases use tags like `v1.2.3+bru.2`. The helper compares the upstream version first, then the numeric IrnBru revision. Packages and `bru list` also show older `-irnbru.N` revisions as `+bru.N`. Downloads and receipts retain their original tags.

The files below set the minimum supported versions and provide fallback downloads. The helper checks the fixed repository’s `manifest.json` (Cloudflare uses `cf-release.json`) over HTTPS. It caches successful checks for 20 minutes and retries failed checks after a minute. Refresh in Packages to check again. When offline or faced with incompatible metadata, the helper keeps the newer installed generation or offers the built-in baseline. An uncached download still needs a connection. An unavailable check does not establish that an installation is current.

The manifest is release metadata, not a separate signed attestation. GitHub controls the mapping from version to asset digest. The helper binds the review to that digest. The installer checks the release fields, size and SHA-256, validates Apple code signatures and the required team and identifier, and verifies the signed bundle version and published code hash where available. It records the release in a protected generation receipt before switching the command. A stale replacement or downgrade fails. The helper checks the active generation again when fulfilling a credential request.

## Compatibility exceptions

- AWS uses the [signed vendor catalog](../Docs/Packages/package-compatibility.md#vendor-releases) and the bundled signed launcher. Homebrew packages such as jq use bottle updates.
- GitHub CLI is a standalone signed executable. Its tag and revision come from the release manifest. Cloudflare and Fly encode revisions in the bundle build number. Fly omits the code hash from its manifest, so the helper reads it from the protected active binary.
- Google Cloud’s schema 1 manifest omits the approval service, architecture and minimum OS. The app fixes those values for its arm64 build. The signed SDK bundle records the upstream version and the manifest supplies the revision and code hash.
- Railway’s published 5.90.8-irnbru.1 predates the #67 fix. Keep the reviewed 5.75.0-irnbru.5 baseline until a compatible release at or above 5.90.8-irnbru.2 is available.

## Minimum versions

Raw XPC clients authenticate the helper before accepting a reply. Each connection requires Developer ID signing, team `ZU76A67LGU`, signing identifier `dev.mxcl.irnbru.helper`, and a Boolean `false` for `com.apple.security.get-task-allow`. The helper is signed with that explicit value so clients can enforce the rule when their sandbox blocks `com.apple.trustd.agent`. Update the helper before installing these clients. `bru list` reads local installation receipts and works with both helper and trust-service lookups blocked. [Client requirement](../Sources/CProcessInfo/include/IrnBruHelperRequirement.h) · [Signed sandbox tests](../Tests/Integration/test-helper-peer.py)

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
| PostHog CLI | [hog/release.json](hog/release.json) |
| Supabase CLI | [supabase/release.json](supabase/release.json) |
| Vercel CLI | [vercel/release.json](vercel/release.json) |
| AWS CLI | [Vendor file manifest](aws/manifest.json) |

The AWS installer assembles Amazon’s pinned distribution with IrnBru’s signed launcher stub. The app carries the stub. The signed catalog carries the package digest and compressed file manifest. The gcloud release maintainer assembles the pinned Google SDK and CPython runtime using the [packaging recipe](gcloud/scripts/build.py), then publishes the signed archive to [irnbru-pm/gcloud](https://github.com/irnbru-pm/gcloud).

To raise the minimum supported release, review the published asset and manifest, update the command’s release pin, and run `python3 Scripts/internal/isotope-catalog.py`. For gh, run `Isotopes/gh/prepare.py` to verify the standalone executable and refresh its Swift catalog. Source development and signing happen in independent maintenance checkouts. [Release workflow](../Docs/Isotopes/isotope-builder.md)
