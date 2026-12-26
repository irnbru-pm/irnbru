# Daily Isotope maintenance

The release builder adapts the reentrant workflow from
av.tap/scripts/build-isotopes.sh. It publishes directly to the selected fork’s
GitHub Releases, without maintaining a Homebrew tap.

Run from the IrnBru checkout. First bless the script using IrnBru's script CLI:

```sh
bru bless "$PWD/Scripts/build-isotopes.sh"
./Scripts/build-isotopes.sh --all --dry-run
./Scripts/build-isotopes.sh --all
```

Daily maintenance runs locally from the primary checkout. For each tracked fork the builder selects the latest upstream release and the highest matching integration revision from published releases, drafts and the app’s pin. A new upstream version starts at revision one. Exit 0 completes the sweep. Exit 75 hands one pinned checkout to the agent. After review and continuation, rerun `--all` to process the remaining forks. An interrupted handoff is stored at `Build/isotope-maintenance/pending-review.json` until the builder verifies its published release.

The helper verifies the live script blessing and launcher authority. Re-bless a changed builder through IrnBru before running it.

The default tool is `gh`. Use `--tool cf` for Cloudflare’s CLI. Select `--tool flyctl` to discover releases from
`superfly/flyctl` and maintain the `irnbru` branch of `irnbru-pm/flyctl`.
Use `--tool az` or `--tool doctl` for Azure and DigitalOcean. Both participate in `--all`. Azure upstream uses tags such as `azure-cli-2.93.0`; DigitalOcean uses `v2.8.0`. Each fork’s `isotope/build.py` tests and signs the reviewed checkout. To retire an older baseline, advance the app’s [release pin](../../Isotopes/README.md).

The dedicated clones live under `Build/isotope-maintenance/<fork-repository-name>`. Use `--clone-root` for another maintenance directory.

When Tundra is mounted, the builder puts tool caches and temporary build trees
under `/Volumes/Tundra/Library/Caches/IrnBru/Isotopes`. Clones and verified
release artifacts stay under the clone root. Pangolin requires Tundra for new
builds. Other Macs use their normal cache locations when Tundra is absent.
Discovery and dry runs do not require the volume.

## Review and resume

Discovery finds the selected upstream’s latest stable release and prepares an upstream merge.
It exits **75** with instructions for the controlling agent, even if Git merged
cleanly. Review the upstream changes, integration goal and complete patch delta.
Resolve conflicts, run checks, and commit intentional changes. Then use the
printed continuation command with the full reviewed commit SHA.

Example shape (substitute the actual tag and commit):

```sh
./Scripts/build-isotopes.sh --continue --tag v2.103.3 --revision 1 --commit FULL_REVIEWED_SHA
```

For gh, continuation runs all Go tests, lint and XPC request-builder checks before
building and signing.

The release vX.Y.Z+bru.N contains gh-darwin-arm64 and manifest.json. Local
outputs remain under Build/isotope-maintenance/vX.Y.Z+bru.N. A retry verifies
and reuses them. It never replaces published bytes. Increase --revision for an
intentional rebuild of the same upstream version.

The builder recognizes existing `-irnbru.N` tags and drafts as the same revision. For new Python-built bundles, review any edits to `isotope/build.py` in the checkout before committing. The upstream version ends at `+`. Keep the full version including `+bru.N` in `CFBundleShortVersionString`. After a merge conflict, check the parser manually.

For flyctl, the current Isotope is revision 2. Preview discovery with
`Scripts/build-isotopes.sh --tool flyctl --revision 2 --dry-run`. Continue
with the tool, tag, revision and reviewed SHA printed at handoff. Review the
version embedded by the fork’s `isotope/build.sh` when changing the upstream tag
or revision. Continuation tests the credential adapter, config and status packages
and runs the fork’s signed bundle build. The assets are `fly-darwin-arm64.tar.gz`
and `manifest.json`. Verification checks the bundle seal, both Developer ID
identifiers, Hardened Runtime, entitlements, architecture and reported version
before publication and again on download. Fly artifacts use the separate
`flyctl-releases` directory. Publish the manifest beside the signed archive.

For Cloudflare, run `Scripts/build-isotopes.sh --tool cf --dry-run`. An upstream
tag such as `cf@1.0.0-rc.4` maps to `v1.0.0-rc.4+bru.1` in `irnbru-pm/cf`.
Release candidates stay marked as prereleases on the fork. Continuation installs
the locked pnpm dependencies, runs the reviewed fork’s bundle build, then runs
its package and credential-flow tests. The release contains
`cf-darwin-arm64.tar.gz` and `cf-release.json`. Verification checks the launcher
code hash against the manifest and permits the JIT entitlement only on the
signed Node executable. Publish `cf-release.json` alongside the archive under a new revision.

An interrupted upload can resume the same draft and fill missing assets.
Different existing bytes, an unexpected asset, changed source, moved upstream
tag, failed signature, failed check, or divergent remote history stops the run.
Inspect the failure; do not force-push or clobber the release to bypass it.

## Distribution boundary

Publishing a stable release makes it eligible for independent discovery. Test against the shipping helper before marking it latest. Preserve the approval service, executable identity, signing team and protocol. Publish a new upstream tag or increment the numeric integration revision for changed bytes. Never replace an existing asset. Upload the matching schema 1 manifest and signed artifact together before publishing. Check the [distribution rules and exceptions](../../Isotopes/README.md). Raise the checked-in minimum separately when older releases must be retired.

Third-party taps are a separate planned compatibility increment. See
[ADR 0037](../ADR/0037-reentrant-isotope-release-maintenance.md).

## Validation

```sh
bash -n Scripts/build-isotopes.sh
python3 Tests/Build/test-build-isotopes.py
```

Offline tests cover manifest/source binding, byte corruption, signer/runtime
validation rejection, read-only discovery, authentication failure, interrupted
draft upload and conflicting remote assets. They do not establish that a real
signed release installs or performs credential operations correctly.

The builder keeps the registered Bash interpreter alive while Python runs so
the helper can verify script ancestry. Invocations require approval unless the
Verified Launcher is endorsed for this exact Blessing. If the published-tag
endpoint returns 404, the builder uses authenticated release listing to find a draft.

The download check restores execute permission on its temporary gh file because
GitHub assets do not preserve POSIX mode bits. It then verifies the signature,
runtime, architecture and version.

The builder also accepts `--tool vercel`, `firebase`, `supabase` and `railway` and includes all four in `--all`. Vercel discovery selects the highest stable CLI tag in its monorepo. [Cloud CLI builds and verification](cloud-deployment-isotopes.md)

## Homebrew core review

Run `Scripts/check-core-post-install` on the local Mac. It downloads the current
Homebrew metadata once, checks recipe and bottle pin drift, resolves core
installs, compares the sandbox's Portable Ruby with Homebrew's pin, and verifies
the reviewed catalog signature and expiry. The audit exits nonzero if any check
fails. Reports and the catalog snapshot are saved under
`Build/core-post-install` by default. Pass a report directory to retain separate
runs for comparison.

## PostHog CLI

Daily discovery includes `--tool hog`. The PostHog/hog repository uses SHA-256 Git objects. Use the full 64-character reviewed commit for continuation. The Apple code hash remains 40 characters. The fork builds the Bun CLI and the Rust symbol processor with locked dependencies. The builder verifies both signatures, permits JIT only on the Bun executable and exercises login help, refusal and logout against an isolated broker before pushing.
