# The daily fork release builder runs from the IrnBru checkout. Preview all candidates with `./Scripts/build-isotopes.sh --all --dry-run`. Its maintenance clones and pending review are under `Build/isotope-maintenance/`. This directory holds the inputs reviewed for shipping the app. [Daily release workflow](../Docs/isotope-builder.md)

| Fork | App input | What to review at handoff |
| --- | --- | --- |
| [gh-cli](https://github.com/irnbru-pm/gh-cli/tree/irnbru) | [Release pin](gh-release.json) and `gh-cli` source submodule | Check Keychain routing and verified helper identity. See [GitHub CLI](../Docs/gh.md) and the fork’s `IRNBRU.md`. |
| [cf](https://github.com/irnbru-pm/cf/tree/irnbru) | [Release pin](cf-release.json) | Check device login, refresh, revocation, profile isolation, and the signed Node runtime. See [Cloudflare CLI](../Docs/cf.md). |
| [flyctl](https://github.com/irnbru-pm/flyctl/tree/irnbru) | [Upstream source pin](fly/upstream.json) and [app build patch](fly/upstream.patch) | Check browser login, refresh, logout, command classification and the broker boundary with descendants. See [flyctl](../Docs/fly.md). |
| [vercel](https://github.com/irnbru-pm/vercel/tree/irnbru) | [Fork pin](cloud/forks.json) | [Login and custody](../Docs/vercel.md) |
| [firebase](https://github.com/irnbru-pm/firebase-tools/tree/irnbru) | [Fork pin](cloud/forks.json) | [Login and custody](../Docs/firebase.md) |
| [supabase](https://github.com/irnbru-pm/supabase-cli/tree/irnbru) | [Fork pin](cloud/forks.json) | [Login and custody](../Docs/supabase.md) |
| [railway](https://github.com/irnbru-pm/railway-cli/tree/irnbru) | [Fork pin](cloud/forks.json) | [Login and custody](../Docs/railway.md) |

Google Cloud uses [pinned vendor inputs](gcloud/upstream.json) and the local credential adapter. AWS uses a signed vendor distribution. These follow their own package update workflows. [Google Cloud CLI](../Docs/gcloud.md) · [AWS CLI](../Docs/aws.md)

## GitHub CLI source checkout

Run `./Scripts/prepare-isotopes.sh` to initialize the pinned gh submodule for development.

`gh-cli` comes from [irnbru-pm/gh-cli](https://github.com/irnbru-pm/gh-cli),
branch `irnbru`. Its pinned commit contains the reviewed credential-routing
integration and helper-identity adaptation. Preparation requires a clean source
checkout, including no untracked files; it never applies patches or discards
local edits. Preserve local work before updating the source pin.

The fork retains upstream and Automic Vault history and attribution. Automic
Vault repositories and releases are unchanged. See `gh-cli/IRNBRU.md` for exact
source provenance and the patch inventory, and the
[release plan](../Docs/isotope-release-plan.md) for the next increments.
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

`Scripts/prepare-aws.py` prepares the pinned vendor package without running its
installer scripts. The complete resource manifest and every native signature are
verified before publication. `IrnBruAWS` is our small signed credential-routing
launcher, not a patched AWS CLI. Both are installed under `/opt/bru`.
