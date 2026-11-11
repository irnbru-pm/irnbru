# 0040: Independent IrnBru product identities

IrnBru uses `dev.mxcl.irnbru` for its app and `dev.mxcl.irnbru.*` for
its helper, signed commands, installation services and IPC endpoints. The
Developer ID team remains `ZU76A67LGU`. Exact signer and identifier checks,
Hardened Runtime requirements and entitlement restrictions remain enforced.

| Component | Identifier |
| --- | --- |
| App | `dev.mxcl.irnbru` |
| Menu helper | `dev.mxcl.irnbru.helper` |
| Rust bru | `dev.mxcl.irnbru.bru` |
| Script runner / av CLI | `dev.mxcl.irnbru.cli` |
| Installer | `dev.mxcl.irnbru.installer` |
| Preparation worker | `dev.mxcl.irnbru.preparer` |
| gh Isotope | `dev.mxcl.irnbru.gh` |
| AWS launcher | `dev.mxcl.irnbru.aws-launcher` |
| GPG command / key helper | `dev.mxcl.irnbru.gpg` / `dev.mxcl.irnbru.gpg-key` |
| SSH key helper | `dev.mxcl.irnbru.ssh-key` |

IPC suffixes are `engine`, `packages`, `approval`, `aws`, `gpg`, `scripts`
and `bru-installer`. The helper alone receives the private Keychain group
`ZU76A67LGU.dev.mxcl.irnbru.helper`, authorized by a new Developer ID profile.
Credential storage uses `dev.mxcl.irnbru.credentials`. The old group is not
added to the new helper's entitlements. New identities start with fresh
credentials, policies, blessings and settings; this rename imports nothing.

Automic Vault 4 and the predecessor AV5 data remain untouched. Import is a
separate, user-approved project; temporary grants and live executions must not
be imported. The existing explicit AV4 AWS import retains its AV4 peer check.
Shared authority terminology continues to follow the
[canonical model](https://github.com/automic-vault/automic-vault/blob/main/docs/domain-language.md).

The installed predecessor and successor share `/opt/bru`; they must not publish
concurrently. Deployment stops the predecessor installer before replacing the
app, disables its login job while preserving the file, and stops its user helper.
Only deployment accepts either app identity to verify the app being replaced;
runtime IPC accepts only the new identities. AV4 services are not stopped.
Existing package generations remain on disk. Old signed integrations must be
replaced with new reviewed generations; a rename is not permission to adopt them.

The gh Isotope must be rebuilt with the new helper requirement and endpoint,
published under a new revision, and pinned by its actual manifest and digest.
The published old manifest and binary are immutable: changing their identity
fields locally or re-signing the cached artifact is not a valid migration.

Swift target names, executable filenames and `AV5_*` build overrides are internal
compatibility names and do not grant authority. They are outside this rename.

## Validation

Apple issued the `IrnBru Helper Developer ID` profile for the new helper ID;
the local validator confirms its team, signing certificate, expiration and
private Keychain authorization. The old AV5 profile is rejected.

The rebuilt gh release is `v2.103.3-irnbru.2`, from source
`2517a648507f9dbee2eb7766e25a94f14d227ffe`, with SHA-256
`c770137a63a0010fb89f948db896ecfa752e8f040d5b1030ae96275b235500eb`.
The blessed release workflow verified the uploaded artifact before and after
publication. App preparation independently downloaded and verified the pinned
release. All 121 Swift tests, three pin-consumer tests, nine release-builder
tests, gh's full Go suite and lint pass; the integrated Rust CLI builds.

Live deployment verified the renamed app, helper, installer and installed bru
signatures. Authenticated management IPC and package IPC pass. The private
Keychain probe can write/read/delete its synthetic item; all unentitled roles
are denied. Untrusted and signed-but-unmanaged gh peers are denied.

The predecessor gh/AWS command symlinks were preserved in a root-only backup
under `/opt/bru/.av5-command-links-*`, with package generations left intact.
They cannot be adopted by the new signature checks. gh was installed afresh
through the reviewed installer and matches revision 2's pinned bytes. AWS was
installed afresh from its tool page and reports version 2.39.3 with launcher
identity `dev.mxcl.irnbru.aws-launcher`. Neither installation imported secrets.
The live installer probes pass, including rejection of invalid packages, stale
AWS updates, removal and the retired jq endpoint. The renamed CLI lists packages
successfully.
