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
5. Attach the release manifest to the gh GitHub release alongside the binary.
   Keep maintenance scripts and documentation here initially. Create a shared
   irnbru-pm/isotopes repository when multiple Isotopes justify it; a tap is not
   required for distribution.
6. Update the app to download one exact released artifact and verify its pinned
   size, digest, expected signer/identifier and runtime requirements. The app's
   reviewed catalog remains authoritative. Remote manifests do not independently
   authorize installation or expand credential access.
7. Install the release through IrnBru, verify its full credential flow and record
   the result before calling the release milestone complete.

## Ongoing maintenance

Use the [reentrant Blessed Script](../../Isotopes/isotope-builder.md), adapted from av.tap:
daily discovery prepares the upstream merge and stops for controlling-agent
review. Explicit continuation names the exact reviewed source commit, then
runs checks, builds, signs and publishes to GitHub Releases.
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

Follow [minimal patches](../ADRs/0005-minimal-isotope-patches.md), the
[current product plan](../../Planning/irnbru-integration-plan.md), and the authoritative shared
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

## Combined maintenance increment

Implemented Scripts/build-isotopes.sh and its offline boundary tests, carrying
over av.tap's discover / review / continue lifecycle. See the
[operator guide](../../Isotopes/isotope-builder.md) and [ADR 0037](../../adr/0037-reentrant-isotope-release-maintenance.md).
Distinct revisions, signed-byte manifests, non-overwriting draft recovery and
a clean reviewed source requirement replace the original builder's formula
updates, tag forcing and cleanup.

The builder is designed for a daily controlling-agent job; no schedule or new
Blessing has been installed and no release was published by this increment.
Next resolve the inherited lint findings, review a concrete gh candidate, then
exercise signing/publication and the app's exact-artifact consumption.

Third-party tap support is planned separately from Isotope hosting. Initial
scope should be explicitly enrolled, namespaced bottle sources; arbitrary Ruby
evaluation, source builds and privileged install hooks are not implied.

## First live release candidate

Reviewed source c78563fc3b578fa04bc46feb7e3387158bb6b11b removes the four
unused plaintext credential parsing helpers. Full Go tests, lint and XPC request
tests pass. The builder signed gh-darwin-arm64, 54,586,448 bytes, SHA-256
4eeb1d2b34ee529b64333625b0a9a71b01f51d0231bc1a14d43c00140138533e.
The fork branch and v2.103.3-irnbru.1 tag point to that source.

The first publication attempt created a draft but stopped because a tag lookup
cannot find drafts. The corrected builder uses authenticated release listing
as a fallback. It will resume this draft and reuse the verified signed bytes.
No accepted app catalog or installed package has been changed.

## Published first release — November 11, 2026

Published and verified:
https://github.com/irnbru-pm/gh-cli/releases/tag/v2.103.3-irnbru.1

The resumed builder reused the original signed artifact and existing draft,
compared both uploaded assets with local files, verified a downloaded executable
before publication, then downloaded and verified again after publication.
The release tag and manifest source match c78563fc3b578fa04bc46feb7e3387158bb6b11b.
The artifact digest and size remain those recorded above.

Live testing fixed three builder issues: preserving the registered Bash parent
for descendant authority, finding drafts outside the published-tag endpoint,
and restoring executable permission on the temporary GitHub download.
Nine offline regression tests and ShellCheck pass. Only the downloaded file's
mode changes; the signed bytes are never rewritten.

The script is blessed but this launcher is not endorsed for automatic runs.
The user approved each authority-granting invocation. After the shell fix, the
Python/gh descendants completed credential requests under the declared script
capability without separate gh prompts. No descendant policy was broadened.

The release publication itself did not update installed gh generations or the
accepted app catalog. Pinned consumption and installation are recorded below.
No daily schedule was created.

## Pinned artifact consumption

App preparation now reads the checked-in Isotopes/gh/release.json and downloads
the exact gh-darwin-arm64 release asset over HTTPS. It validates the pinned size
and SHA-256, expected Developer ID signer/identifier, Hardened Runtime, absence
of entitlements and arm64 architecture before accepting a download, and checks
cached artifacts again on every build. A failed download/verification leaves
the previous artifact and generated catalog intact.

The app embeds the original release bytes without rebuilding or re-signing gh.
The audit source submodule is pinned to the matching c78563fc3 source commit.
Catalog version remains upstream v2.103.3; the digest distinguishes this Isotope
revision so the existing major/minor update policy retains its meaning.
The online manifest is not installation authority.

Live validation completed with the rebuilt app installed at
/Applications/IrnBru.app and its packaged integration update applied. The
installed /opt/bru/bin/gh reports 2.103.3-irnbru.1 and matches the pinned release
SHA-256 exactly. An authenticated GitHub API request returned mxcl through the
existing credential flow. The app passes strict signature verification.

All 116 Swift tests and three pin-consumer tests pass. The signed IPC probe
rejects unsigned/untrusted peers and a correctly signed but unmanaged gh peer.
The previous installed generation remains intact; no authorization policy was
broadened.

The app source is now hosted at https://github.com/irnbru-pm/irnbru (private),
with main pushed and the independent gh source submodule pinned to the release
commit. Existing Automic Vault repositories were not moved.
