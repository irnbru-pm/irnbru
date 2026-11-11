# Reentrant Isotope maintenance without a tap

Accepted November 11, 2026.

Adapt av.tap's Blessed Script workflow for IrnBru: daily discovery, preparation
of the upstream change, an explicit controlling-agent review handoff, and
continuation to test, build, sign and publish. Start with gh only. No Automic
Vault repository, automation or release is modified.

## Decisions

- The script declares GitHub write and GPG local-signing capabilities. It uses
  the existing IrnBru snapshot runner. A Blessing permits only the declared
  gated operations under the existing model; it is not a build sandbox.
- Discovery targets cli/cli explicitly, not the fork's GitHub parent (which may
  be Automic Vault). Keep upstream tags in a separate local ref namespace.
- Use a dedicated maintenance clone. Preserve published history with merges,
  and hand off even when the merge succeeds. Do not force-reset branches, force
  tags or clean away local files.
- Continuation requires the full reviewed source SHA and exact upstream tag.
  Tests and builds use an export of that committed tree, not ignored/untracked
  files in the maintainer's checkout. Conflicts and failing checks block release.
- Release names include the upstream version and explicit Isotope revision.
  Sign only with the expected Developer ID identity; verify the signer,
  identifier, Hardened Runtime, absence of entitlements and architecture.
- Publish a raw gh binary and manifest directly to the gh fork's GitHub Releases.
  The manifest records upstream/source commits, toolchain/build configuration,
  compatibility, signer and final signed bytes' digest/size. No formula is
  generated and no Homebrew installation test substitutes for IrnBru testing.
- Preserve validated local outputs between retries. Upload through a draft;
  compare existing assets and upload only missing ones. Verify downloaded
  bytes before publishing and again afterward. Never clobber assets or move
  release tags. A conflicting draft needs explicit investigation.
- Existing completed releases are verified rather than rebuilt. Authentication,
  network and service errors are failures, not evidence that a release is absent.
- The script does not update the app's source pin or accepted artifact catalog.
  Published release metadata alone has no installation or credential authority.
  The later app-consumption increment still needs exact-artifact installation
  and live credential-flow validation.

## Taps

Third-party tap support is a separate, planned package-manager compatibility
milestone. It is not needed to distribute our Isotopes. Begin that work with
explicit tap enrollment, namespaced package/source identity and bottle metadata;
review how formula metadata is obtained without executing arbitrary formula Ruby
inside privileged or credential-owning processes. Source builds, install hooks,
services and casks need their own scope. No tap support is enabled by this ADR.

## Limits

This is release engineering run by the maintainer or controlling agent, not an
unattended guarantee that upstream changes preserve the Isotope's security goal.
Signing keys remain local. The first version has no scheduler installed, no
notarization claim, and no blanket support for additional Isotopes.
