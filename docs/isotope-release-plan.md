# IrnBru Isotope maintenance and releases

Agreed November 11, 2026. Start with gh. Automic Vault repositories, releases,
automation and users remain untouched; IrnBru owns a separate fork and lifecycle.

## First increment: a clean gh source pin

Create irnbru-pm/gh-cli as a fork preserving the existing history and licenses.
Use an irnbru branch based on the exact source already shipped in this app:
222f7840e0aae5c6d7945525cd26fb1aa8b6ec27 from automic-vault/gh-cli.
Commit the existing AV5 service/identity adaptation there, rather than applying
an uncommitted patch after submodule checkout. Switch the app's submodule only
after the new commit is published and fetchable.

The actual cli/cli v2.103.3 upstream commit is
63837fb778d6a39f02be0ce76ff89f2bc8d74bdc. The inherited AV tag with the same name
points to the patched source commit above. Preserve this provenance explicitly;
do not use an inherited tag name as proof of upstream source identity.

Keep the current signing identifier, Team ID, IPC endpoint and protocol. These
are compatibility/security identities, not branding. This increment changes
source ownership and preparation, not credential authority or accepted artifacts.
Keep inherited GitHub Actions disabled until reviewed. Do not copy credentials
or release secrets from Automic Vault.

## Next: one independently released gh artifact

1. Define upstream version and Isotope revision separately. The first release
   name is v2.103.3-irnbru.1. A new patch or rebuild gets a new revision; never
   replace assets under an existing release.
2. Record upstream repository/commit, source commit, Isotope revision, Go/Xcode
   toolchain, architecture and minimum macOS, build arguments, artifact size and
   SHA-256, signing identifier and Team ID, and required integration protocol.
   Hash the final signed artifact. Code signing timestamps mean identical source
   is not a promise of byte-identical signed output.
3. Run upstream tests plus the credential routing and XPC context tests. Test
   helper absence, wrong identity, denied requests and integration compatibility
   with the signed IrnBru app. Never use production credentials in CI.
4. Build on a reviewed macOS toolchain. Initially sign and publish through a
   controlled local release command. Pull-request jobs receive no signing keys,
   notarization credentials or release-write authority.
5. Create irnbru-pm/isotopes when publishing the first release. It will hold
   release manifests, maintenance conventions and update tracking. Avoid a
   separate catalog service or automation framework before the gh path works.
6. Update the app to download one exact released artifact and verify its pinned
   size, digest, expected signer/identifier and runtime requirements. The app's
   reviewed catalog remains authoritative. Remote manifests do not independently
   authorize installation or expand credential access.
7. Install the release through IrnBru, verify its full credential flow and record
   the result before calling the release milestone complete.

## Ongoing maintenance

Automate discovery of upstream releases into reviewable update PRs only.
Compare the upstream change and the complete Isotope delta; preserve focused
security tests. Conflicts, failed tests or unreviewed protocol changes block
publication. Never fall back to stock gh while claiming credential integration.

Maintain a short patch inventory with purpose and upstream removal opportunities.
Keep patches minimal; do not copy unrelated AV features into IrnBru merely
because they exist. The initial fork preserves the working baseline; separately
audit inherited custom remote handling, branding and automation before release.

## Scope

gh is the only source fork in this increment. AWS remains a verified vendor
distribution plus our signed launcher. SSH Agent and GPG Signing are built-in
integrations. A package's installation does not grant credential authority.

Follow [minimal patches](adr/0005-minimal-isotope-patches.md), the
[current product plan](irnbru-integration-plan.md), and the authoritative shared
[domain language](https://github.com/automic-vault/automic-vault/blob/main/docs/domain-language.md),
[architecture](https://github.com/automic-vault/automic-vault/blob/main/docs/architecture.md)
and [positioning](https://github.com/automic-vault/automic-vault/blob/main/docs/positioning.md).

## Bootstrap status — November 11, 2026

Prepared the independent source checkout at ~/src/irnbru-gh-cli, branch irnbru,
commit c779fe915df1d9e677a75bc8c86907fa0ba32f9c. Its origin is
https://github.com/irnbru-pm/gh-cli.git. This commit includes the existing endpoint
adaptation and IRNBRU.md with provenance, patch inventory and validation results.

Focused keyring tests, the macOS XPC request-builder tests and go test ./...
passed. make lint reports four inherited unused functions in unchanged
internal/config/refreshable.go; this is recorded as a pre-release maintenance item.

Published the source commit at https://github.com/irnbru-pm/gh-cli.
The app now pins that fetchable commit, with no local patch application.
Preparation rejects tracked and untracked source changes without discarding
them. A temporary-repository test covers both refusal cases and a clean checkout.

The fork's inherited Actions are disabled. No signing secrets were transferred,
no inherited release tags were pushed, and no binary release was published.
The four inherited lint findings remain a pre-release maintenance item.

Next: review inherited divergence and automation, then implement the controlled
gh artifact build/sign/release command and its exact release manifest. Keep
the app's current local source-build path until a verified release exists.

Publication verification: the remote irnbru branch resolves to the recorded
commit, is the default branch, and Actions reports enabled=false. A fresh shallow
HTTPS clone had a clean working tree; keyring tests and an unsigned CLI build
passed. Preparation fixture tests and shell syntax checks passed. No installed
app or package was replaced for this source-only increment.
