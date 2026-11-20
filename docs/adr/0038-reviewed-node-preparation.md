# Reviewed Node preparation and installer responsibilities

## Process and authority boundary

The installed Rust `bru` uses its integrated mode. For installation it sends
formula names over code-signature-checked XPC to the Swift menu bar helper. It
cannot supply trusted manifests, artifact URLs, worker commands or publication
paths. The main app is a view onto that helper's model.

The helper asks the separate privileged Swift installer to prepare a job. The
installer verifies and launches its bundled Rust `bru-prepare` under the
non-login `_irnbru_prepare` account and mandatory job-local sandbox. Rust resolves,
downloads, verifies, extracts and relocates bottles. Its output is evidence,
never installation authority. Neither package code nor arbitrary hooks run in
the privileged installer or credential-owning helper.

The Swift installer independently validates the resulting dependency graph,
complete manifests and public links. The menu bar helper reviews the concrete
plan and obtains approval. Publication requires the same authenticated helper
connection, one-use job ID, exact plan digest and expected installation state.
Only the Swift installer seals protected generations and publishes links.
The standalone Rust manager retained in the source is not the installed CLI's
installation path.

## Reviewed preparations

Extend ADR 0030's no-hook rule only with explicit, versioned adaptations for
`ca-certificates`, `openssl@4` and `node`. Match the complete API hook definitions
against checked-in fixtures. Changes and all other hooks remain errors. Do not
invoke the legacy general hook executor or its unknown-script fallback.

CA preparation additionally checks the packaged script's SHA-256 against the
reviewed native implementation. It exports certificates from the system and
system-root keychains with the fixed OS `security find-certificate` invocation,
then evaluates trust in process and applies the existing Mozilla merge and
excluded-key rules. Permit that OS utility and read-only access to the system
keychain in the worker sandbox; no package executable permission or system
write permission is added. No user login keychain or IrnBru Secret is an input.
Failure to read/evaluate the required inputs must not become a script fallback.

The resulting bundle is stored as `runtime/cert.pem` inside the CA generation.
Its SHA-256 is part of generation identity, so a different trust snapshot also
changes dependent generation identities. Do not reuse the old CA cache.
A trust-store change does not mutate an installed generation: a later reviewed
installation/upgrade prepares a new snapshot.

Node and OpenSSL receive immutable copies of that bundle. Their launchers also
set `OPENSSL_MODULES` to the exact OpenSSL generation unless explicitly supplied.
The compiled module default is replaced with a path below `/dev/null`, which
cannot contain modules; this avoids retaining a stale or mutable fallback. Public shell launchers
set `SSL_CERT_FILE` to their exact generation's bundle when the caller has not
set it, then exec the relocated real binary in `runtime/bin`. This avoids trying
to expand fixed-size OpenSSL default-path strings. The environment override is
ordinary TLS configuration, not a credential gate or an execution restriction;
explicit user TLS settings retain their normal behavior. Direct invocation of
the internal binary bypasses this default setup.

Keep npm in Node's `libexec/lib/node_modules/npm`; command links and manual pages
refer to this protected copy instead of a mutable shared npm directory. Ordinary
project installs remain supported. This does not introduce npm installation or
execution authorization, and does not make the protected prefix writable for
`npm install -g` or npm self-updates.

Required generated runtime assets are distinct from supplied editable examples.
ADR 0034 still applies to general `etc.example`/`var.example` content. This change
publishes nothing into system `/etc` or `/var`.

The reviewed uvwasi pkg-config adaptation pins its libuv include/library paths
to the dependency generation instead of the shared prefix. Its exact expected
fields must match before replacement. Abseil gtest/gmock header filenames in
compiled assertion diagnostics are excluded from runtime-path rejection only
for the recognized header-path shape in libabsl Mach-O files.

Node 26's embedded `process.config` snapshot and JSON build configuration
contain header/linker search paths and its original installation prefix. The
runtime audit recognizes only the serialized-string headers, exact JSON fields,
and libnode ABI used by this reviewed bottle; unknown remaining paths still
fail. These build metadata values do not authorize library loading. Installed
Mach-O load commands remain generation-pinned. Native-addon build compatibility
must be validated separately; the exception is not a promise that every embedded
build path works after relocation.

Initial installation may review replacements of already-installed dependencies
using the existing upgrade transaction, as specified by ADR 0039. It still
cannot replace the requested package itself without an explicit upgrade.

Node and OpenSSL use `full-bottle-v4`: their protected `runtime/lib -> ../lib`
link preserves executable-relative dylib lookup after moving executables behind
the TLS launchers. No shared search directory is introduced. CA and uvwasi use
`full-bottle-v3`; unchanged hook-free packages retain
v2 identities. Swift validates v3's supported package names and binds the CA
bundle digest to its manifest entry. Existing v2 generations remain readable
and upgradeable; no automatic removal or mutation is introduced.

The initial public-link budget was 16,384 paths per reviewed graph (the tested Node graph
has 10,835, chiefly OpenSSL documentation and Node assets). Bulk Homebrew migration
raised that budget to 65,536 to accommodate larger packages and shared dependency
graphs. Onboarding retries oversized groups with fewer requested packages per approval. Canonical parent/leaf
collision checks use set membership, avoiding quadratic work. The manifest byte,
package-count, payload-size, path-safety and approval-binding limits remain in
force; exceeding the public-link budget still rejects the entire plan.

## Validation

Rust preparation tests (53), native CA regression tests (19) and 64 Swift
installation tests pass. The full 25-package Node graph prepares, forms a reviewable plan and
seals successfully. Under the real isolated preparation account, CA output
matches the unprivileged snapshot; unrelated reads/writes and arbitrary
execution remain blocked.

November 11, 2026: installed the complete Node 26.13.0_2 graph through the
isolated worker and explicit app review, then exercised a reviewed upgrade to
the v4 runtime layout. Public commands report Node 26.13.0, npm/npx 11.20.0 and
OpenSSL 4.1.0. Registry HTTPS succeeds; a local self-signed TLS server is rejected.
A temporary, self-authored package installs offline with npm and runs through
npx. Node, OpenSSL and CA generations are not user-writable; old dependency
payloads remain. Native addons and third-party lifecycle scripts were not tested.

The test machine's v1 lz4/xz/zstd public links were explicitly migrated with user
approval, backed up under `/opt/.bru-v1-dependency-links.drtyl4ft`; their payloads
were preserved. Normal installation still does not silently migrate v1 receipts.
