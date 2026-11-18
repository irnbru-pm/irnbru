# Isotope sources

Isotope source is pinned to published commits in IrnBru-owned forks:

```sh
./scripts/prepare-isotopes.sh
```

`gh-cli` comes from [irnbru-pm/gh-cli](https://github.com/irnbru-pm/gh-cli),
branch `irnbru`. Its pinned commit contains the reviewed credential-routing
integration and helper-identity adaptation. Preparation requires a clean source
checkout, including no untracked files; it never applies patches or discards
local edits. Preserve local work before updating the source pin.

The fork retains upstream and Automic Vault history and attribution. Automic
Vault repositories and releases are unchanged. See `gh-cli/IRNBRU.md` for exact
source provenance and the patch inventory, and the
[release plan](../docs/isotope-release-plan.md) for the next increments.
App builds use the independently released binary pinned in gh-release.json.
prepare-gh.sh downloads that exact artifact and verifies its bytes, expected
Developer ID signer/identifier, Hardened Runtime, empty entitlements and arm64
architecture. It does not build or re-sign gh, or trust a remote manifest to
change the pin. prepare-isotopes.sh is only for source development.

To adopt another release, review its source and manifest, update gh-release.json
and the source submodule together, then prepare, test and rebuild the app. The
catalog keeps the upstream version for major/minor update policy; the reviewed
digest distinguishes Isotope revisions and same-version integration updates.

The `dev.mxcl.irnbru.approval` endpoint serves managed gh credential
requests. The management endpoint `dev.mxcl.irnbru.engine` is separate. Only the menu helper
has private Keychain access; credential values are not part of management
snapshots.

AWS CLI currently uses a reviewed vendor distribution; there is no AWS CLI fork
in the AV organization. Do not create a pretend Isotope or clone unrelated tools.
SSH agent and GPG signing are built-in integrations, not additional Isotope clones.

`scripts/prepare-aws.py` prepares the pinned vendor package without running its
installer scripts. The complete resource manifest and every native signature are
verified before publication. `IrnBruAWS` is our small signed credential-routing
launcher, not a patched AWS CLI. Both are installed under `/opt/bru`.
