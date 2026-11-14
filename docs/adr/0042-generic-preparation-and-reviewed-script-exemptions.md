# Generic preparation and reviewed script exemptions

Supersedes the package-specific preparation and manual lifecycle exceptions in
ADRs 0038 and 0041. The installed CLI continues to request work over authenticated
XPC. The isolated Rust worker prepares; the Swift helper owns Approval; the
privileged Swift installer alone seals and publishes.

## Declarative operations

Interpret the formula JSON with one confined runner, regardless of package name.
Preflight every recipe in the dependency closure before preparation. Unsupported
operations abort; they are not silently skipped or converted into instructions.
Container's previous manual-success exception is removed.

File operations are confined to the unpublished keg. Symlink creation supports
bounded source globs, checks ancestors and each resolved operand, replaces only
an explicitly permitted leaf, and emits relative targets. It never follows a
symlink to write. Configuration link inputs may be copied from an unambiguous
regular file in a declared dependency's prepared configuration examples; this
copies a snapshot rather than granting writes to another keg. Supplied defaults
remain keg-local etc.example/var.example, with no live system configuration
publication. Unknown or ambiguous inputs fail.

## Script exemptions

A run step requires an entry reviewed in source control. An entry binds the
package name, entire typed invocation (including arguments, guards and execution
options), exact script bytes, and allowed subprocess executables. Matching only
the package name, filename or upstream version is never enough. Validate every
exempt script before the recipe begins and recheck immediately before execution.
Changed bytes or invocation fail closed until reviewed; no fallback execution.

The initial exemption is the ca-certificates script whose SHA-256 is
`da9391b40cabf30802bab7f27cfbdd4292bbc79155a4731e671526351ee24825`.
The complete reviewed source is stored under bru/fixtures/script-exemptions.
The original script runs instead of the native CA reimplementation. Its macOS
branch reads system trust and the supplied Mozilla bundle and writes the merged
bundle beside its destination. It does not access user Keychains or make network requests.

Scripts run as the isolated preparation account, never root or the requesting
user. They inherit the existing deny-default preparation sandbox: writes stay within
that installation job, reads exclude user Keychains, and executable paths are
allowlisted. This is job-wide confinement, not per-keg isolation. Scripts inherit
the worker's download network permissions and can affect other staged kegs;
review must account for that authority. Exact code matching is essential.
macOS rejects applying a different second Seatbelt profile; we do not grant an
unsandboxed launch exception to work around it.
The environment is cleared, PATH fixed, startup-file loading disabled, execution
bounded, and descendants remain in the installer's worker process group. The
outer worker sandbox remains in force. No script may publish or approve files.

## Generic relocation

Relocation uses observed paths, bottle metadata and the declared dependency
graph, without package-name adapters. Public-prefix file references require an
unambiguous owning package. Ordinary text and load-command paths can grow.
Compiled strings that cannot grow use immutable short aliases under
`/opt/bru/pkg/.<token>`, using URL-safe base64 of the first 64 bits of the full target's SHA-256. Leading slash padding
preserves binary offsets without turning a file path into a directory path.
Insufficient space, unresolved paths and ambiguous ownership fail closed.

The Swift installer derives each alias name itself and checks that its full
target exists in the exact own/dependency generation manifests. A shortened hash
is only a locator: an existing alias must have precisely the same full target,
or installation fails. Aliases are protected, included in review through the
manifest, activated only after approval and sealing, and retained permanently
with old generations. Upgrades never retarget or remove them. Recovery creates
aliases idempotently before publishing command links.

`full-bottle-v6` binds the prepared tree digest (including machine-dependent
script output) and dependency identities before relocation. Manifests also bind
relocation targets. Old recipe formats remain readable solely for existing
installations and upgrades; new preparation has no package-name recipes.

Compiled Markdown help lines of the form ``- `<executable-path>` e.g. `/path` ``
are diagnostic examples of user input, not runtime dependency references. The
residual-path scan excludes only that complete line in Mach-O files, preserving
checks on other paths in the same compiled string and on all non-binary files.
This addresses uv's embedded Python-selection help without a package-name bypass
or permission for arbitrary public-prefix runtime lookups.
