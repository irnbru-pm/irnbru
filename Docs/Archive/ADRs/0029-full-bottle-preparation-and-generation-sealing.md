# Full bottle preparation and generation sealing

Homebrew layout and runtime-pinning requirements are superseded by
[ADR 0055](../../adr/0055-versioned-homebrew-kegs.md). Credential-integrated distributions
retain their existing generation rules.


Follow-up: [ADR 0030](0030-isolated-bottle-installation-jobs.md) implements the
isolated job and approved activation requirements below for supported initial
installs. System config/data publication remains deferred. This record describes
the preceding preparation/sealing increment and its original validation scope.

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
384 MiB per file, 2 GiB per package, 128 KiB identity, 8 MiB manifest.
The integrated preparer additionally enforces limits during streaming extraction:
1 GiB compressed input, 2 GiB + 64 MiB expanded tar data (including headers and
padding), 384 MiB per regular entry, 64,000 tar entries including metadata, and
16 KiB per metadata extension. Headers pass those checks before reaching the tar
unpacker. GNU long paths and ordinary PAX metadata work; PAX size overrides,
sparse files, hard links and special files are rejected. The bounded path accepts
only gzip bottles; other compression formats remain unsupported until their
decoder memory requirements are bounded too.

Advertised and actual download sizes are checked independently. Budget failures
are permanent, not retried, and the extraction task is joined and its temporary
tree discarded before return. Cancellation reaches both the transfer and tar
reader. SHA-256 still covers the complete downloaded body before output is
accepted. These are per-bottle limits, not a production job quota: aggregate job
storage, process memory/CPU limits, relocation subprocess cancellation and worker
isolation remain required before enabling a production service.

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
- Bound aggregate job storage and worker memory/CPU, and constrain worker
  filesystem/network authority; enforce cancellation through relocation subprocesses.
- Bind human Approval to the request, source identities, dependency closure and
  expected installed state; deny on disconnect or changed state.
- Copy/verify completed output in protected staging, verify all dependency receipts,
  and activate through recoverable transactions and conflict-safe public links.
- Add separately bounded system config/data publication. No shared-write hook
  exception or generic root filesystem API.

Validation: complete zstd/xz/lz4 trees prepared and sealed in temporary prefixes;
no root setup or live command activation performed. See the reproducible
`Scripts/test-full-bottle-preparation.sh` check.
