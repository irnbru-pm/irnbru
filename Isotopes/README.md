# Isotope sources

Clone AV organization forks here as pinned submodules. Keep AV5-specific changes
as small, tracked patches so a fresh checkout can reproduce the working tree:

```sh
./scripts/prepare-isotopes.sh
```

`gh-cli` is cloned from `automic-vault/gh-cli`, which already carries the upstream
credential-routing patches. `patches/gh-cli-av5.patch` changes its approval service
and expected server identity to AV5. The submodule appears locally modified after
patch application; its gitlink intentionally remains at the published AV commit.
Do not replace it with an unpublished local commit.

The `com.automicvault.av5.approval` endpoint serves managed gh credential
requests. The management endpoint `.av5.engine` is separate. Only the menu helper
has private Keychain access; credential values are not part of management
snapshots.

AWS CLI currently uses a reviewed vendor distribution; there is no AWS CLI fork
in the AV organization. Do not create a pretend Isotope or clone unrelated tools.
SSH agent and GPG signing are built-in integrations, not additional Isotope clones.

`scripts/prepare-aws.py` prepares the pinned vendor package without running its
installer scripts. The complete resource manifest and every native signature are
verified before publication. `AV5AWS` is our small signed credential-routing
launcher, not a patched AWS CLI. Both are installed under `/opt/irnbru`.
