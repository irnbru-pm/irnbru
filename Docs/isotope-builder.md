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

The local Codex automation runs `--all` daily. For each tracked fork the builder selects the latest upstream release and the highest matching integration revision from published releases, drafts and the app’s pin. A new upstream version starts at revision one. Exit 0 completes the sweep. Exit 75 hands one pinned checkout to the agent. After review and continuation, rerun `--all` to process the remaining forks. An interrupted handoff is stored at `build/isotope-maintenance/pending-review.json` until the builder verifies its published release.

The helper verifies the live script blessing and launcher authority. Re-bless a changed builder through IrnBru before running it.

The default tool is `gh`. Use `--tool cf` for Cloudflare’s CLI. Select `--tool flyctl` to discover releases from
`superfly/flyctl` and maintain the `irnbru` branch of `irnbru-pm/flyctl`.
Use `--tool az` or `--tool doctl` for Azure and DigitalOcean. Both participate in `--all`. Azure upstream uses tags such as `azure-cli-2.93.0`; DigitalOcean uses `v2.8.0`. Each fork’s `isotope/build.py` tests and signs the reviewed checkout. The app invokes the same builder at the exact commit in [forks.json](../Isotopes/cloud/forks.json). Advance that pin and its integration version together after reviewing a fork update.

The dedicated clones live under `build/isotope-maintenance/<fork-repository-name>`. Use --clone-root for another maintenance directory. Do not point
it at the app's detached Isotope submodule.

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
building and signing. The first release removes the four inherited unused plaintext-parsing helpers;
full tests and lint pass for reviewed source c78563fc3.

The release vX.Y.Z-irnbru.N contains gh-darwin-arm64 and manifest.json. Local
outputs remain under build/isotope-maintenance/vX.Y.Z-irnbru.N. A retry verifies
and reuses them. It never replaces published bytes. Increase --revision for an
intentional rebuild of the same upstream version.

For flyctl, the current Isotope is revision 2. Preview discovery with
`Scripts/build-isotopes.sh --tool flyctl --revision 2 --dry-run`. Continue
with the tool, tag, revision and reviewed SHA printed at handoff. Review the
version embedded by the fork’s `isotope/build.sh` when changing the upstream tag
or revision. Continuation tests the credential adapter, config and status packages
and runs the fork’s signed bundle build. The assets are `fly-darwin-arm64.tar.gz`
and `manifest.json`. Verification checks the bundle seal, both Developer ID
identifiers, Hardened Runtime, entitlements, architecture and reported version
before publication and again on download. Fly artifacts use the separate
`flyctl-releases` directory. App packaging still uses its pinned source and patch.

For Cloudflare, run `Scripts/build-isotopes.sh --tool cf --dry-run`. An upstream
tag such as `cf@1.0.0-rc.4` maps to `v1.0.0-rc.4-irnbru.1` in `irnbru-pm/cf`.
Release candidates stay marked as prereleases on the fork. Continuation installs
the locked pnpm dependencies, runs the reviewed fork’s bundle build, then runs
its package and credential-flow tests. The release contains
`cf-darwin-arm64.tar.gz` and `cf-release.json`. Verification checks the launcher
code hash against the manifest and permits the JIT entitlement only on the
signed Node executable. Shipping new bytes requires updating the app’s reviewed
pin in `Isotopes/cf-release.json`.

An interrupted upload can resume the same draft and fill missing assets.
Different existing bytes, an unexpected asset, changed source, moved upstream
tag, failed signature, failed check, or divergent remote history stops the run.
Inspect the failure; do not force-push or clobber the release to bypass it.

## Distribution boundary

Publishing is separate from shipping through IrnBru. The app still uses its
reviewed catalog and local source build until the pinned-artifact consumer is
implemented and the exact release passes installation and live integration tests.
A GitHub manifest is provenance metadata, not new installation authority.

Third-party taps are a separate planned compatibility increment. See
[ADR 0037](adr/0037-reentrant-isotope-release-maintenance.md).

## Validation

```sh
bash -n Scripts/build-isotopes.sh
python3 Scripts/test-build-isotopes.py
```

Offline tests cover manifest/source binding, byte corruption, signer/runtime
validation rejection, read-only discovery, authentication failure, interrupted
draft upload and conflicting remote assets. They do not establish that a real
signed release installs or performs credential operations correctly.

November 11 validation: six offline tests, Bash syntax and ShellCheck passed.
A live read-only discovery found cli/cli v2.103.3 and reported the review handoff
without cloning or publishing. The binary verifier also passed against the
existing installed gh, checking the real Developer ID requirement, runtime
flags, entitlements, architecture and version. No signing or release upload was
performed, and this is not a signed-release end-to-end validation.

The first live run exposed two issues now fixed and regression-tested:
keep the registered Bash interpreter alive while Python runs, and look up draft
releases through authenticated listing when the published-tag endpoint returns
404. After preserving Bash, discovery and continuation reached GitHub operations
without extra descendant credential prompts. Invocations still require Approval
unless their Verified Launcher is explicitly endorsed for this exact Blessing.

The local artifact for v2.103.3-irnbru.1 passed full Go tests, lint, XPC
request-builder tests and signing verification. The draft was resumed and published; post-publication download verification
passed. Results are recorded in the release plan.

The published-download check restores execute permission on its temporary gh
file because GitHub assets do not preserve POSIX mode bits. It then verifies
the signature, runtime, architecture and version. This case is covered by the
ninth offline regression test. v2.103.3-irnbru.1 is published and verified; the
app's pinned-artifact consumer remains the next increment.

The builder also accepts `--tool vercel`, `firebase`, `supabase` and `railway` and includes all four in `--all`. Vercel discovery selects the highest stable CLI tag in its monorepo. [Cloud CLI builds and verification](cloud-deployment-isotopes.md)
