# Generic preparation and reviewed script exemptions

The installer launches the signed Rust worker as a dedicated unprivileged preparation account in a private job directory. The CLI supplies formula names. The helper approves the resolution, and the installer verifies and seals the worker’s output before installing it. Package code must never acquire the installer’s root authority.

## Declarative operations

Interpret Homebrew core bottle recipe JSON with one confined runner, regardless of package name.
Preflight every recipe in the dependency closure before preparation. Unsupported
operations abort; they are not silently skipped or converted into instructions.

File operations are confined to the unpublished keg. Symlink creation supports
bounded source globs, checks ancestors and each resolved operand, replaces only
an explicitly permitted leaf, and emits relative targets. It never follows a
symlink to write. Configuration link inputs may be copied from an unambiguous
regular file in a declared dependency's prepared configuration examples; this
copies a snapshot rather than granting writes to another keg. Activation installs prepared configuration in `/opt/bru/etc`. Variable data stays in `var.example`. Unknown or ambiguous inputs fail.

## Script exemptions

A run step requires an entry reviewed in source control. An entry binds the
package name, entire typed invocation (including arguments, guards and execution
options), exact script bytes, and allowed subprocess executables. Matching only
the package name, filename or upstream version is never enough. Validate every
exempt script before the recipe begins and recheck immediately before execution.
Changed bytes or invocation fail closed until reviewed; no fallback execution.

The initial exemption is the ca-certificates script whose SHA-256 is
`da9391b40cabf30802bab7f27cfbdd4292bbc79155a4731e671526351ee24825`.
The [original script](../../Native/bru/preparation/script-exemptions/ca-certificates.sh)
is a compatibility fixture. The worker now takes the exact script SHA-256 from
the [signed CA pin](../Packages/package-compatibility.md#reviewing-a-new-ca-certificates-script)
and passes the verified bytes directly to Bash. The worker still defines the
invocation and allowed executables.
The reviewed script’s macOS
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
outer worker sandbox remains in force. Only the installer can put files into the live prefix after approval.

For relocation, receipt identity and dependency links, see [versioned Homebrew kegs](0055-versioned-homebrew-kegs.md).
Third-party tap formulae use the sandboxed Ruby path described in the
[tap compatibility guide](../Packages/package-compatibility.md#third-party-formulae)
and the [package approval ADR](0048-approve-resolved-bottles-before-preparation.md#tap-inputs-and-installation-review).
