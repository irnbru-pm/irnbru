# Full bottle preparation and generation sealing

First publication-boundary increment under ADR 0028. This adds a developer
preparation executable and an internal sealing primitive, not a public install API.

## Preparation

`bru-prepare NEW-DIRECTORY FORMULA...` runs without root/setuid, uses the existing
core resolver and verified downloader, rejects Isotopes and installation hooks,
and preserves the complete extracted package trees. It never writes installed
state, command links, system configuration or runtime data.

A generation identity binds recipe `full-bottle-v1`, name/version, selected bottle
URL/tag/digest, metadata digest, and exact direct dependency generations. SHA-256
of the identity's exact JSON bytes names the generation. Dependencies recursively
bind their own dependencies. The prepared file manifest separately binds resulting
bytes; a previously sealed identity cannot be reused with different contents.

Relocation maps the package and its declared dependency closure into
`/opt/bru/pkg/NAME/GENERATION`. Unrelated requested packages do not affect those
mappings. Detect unresolved old-keg and mutable public bin/lib/resource and opt references after relocation,
including slash-padded binary paths, and reject the result. Runtime-assembled paths
remain the user-report/mitigation exceptions agreed in ADR 0028.

The output has per-generation manifests and a final plan marker written only
after the complete request finishes. It preserves directories, regular files and
symlinks; special files and hard links are rejected. Limits: 32,000 entries,
256 MiB per file, 2 GiB per package, 128 KiB identity, 8 MiB manifest.
These are post-extraction limits: extraction resource budgeting must be added
before enabling the worker as a production service.

## Sealing boundary

Swift independently validates schema, provenance-field shape, sizes, names,
explicit parent directories, case/normalization collisions and symlink topology.
Symlinks must resolve inside the same generation; cross-generation and system
links remain unsupported until their destination receipts/ownership are checked.
This does not roll back the intended etc/var layout: path rewriting and permission
to publish configuration are separate operations.

The internal sealer copies only declared bytes through no-follow directory
handles, verifies hashes and source-link targets, and creates protected modes
(555 executables, 444 resources, non-writable-to-other-users directories). It writes
an intrinsic receipt and syncs the tree before publishing the complete generation.
Retained generations are verified before reuse. Failed staging is inaccessible to
other users, and no command links or active receipts are changed in this increment.

The sealer is absent from public installer IPC. A valid manifest/hash is not
provenance or Approval. The current developer preparer runs as the invoking user;
its output is untrusted and is exercised only in temporary-prefix tests.

## Required before activation

- Provision and authenticate a separate preparation identity with bounded job
  storage; validate signed worker identity and bind outputs to the live job.
- Constrain extraction resources and worker filesystem/network authority.
- Bind human Approval to the request, source identities, dependency closure and
  expected installed state; deny on disconnect or changed state.
- Copy/verify completed output in protected staging, verify all dependency receipts,
  and activate through recoverable transactions and conflict-safe public links.
- Add separately bounded system config/data publication. No shared-write hook
  exception or generic root filesystem API.

Validation: complete zstd/xz/lz4 trees prepared and sealed in temporary prefixes;
no root setup or live command activation performed. See the reproducible
`scripts/test-full-bottle-preparation.sh` check.
