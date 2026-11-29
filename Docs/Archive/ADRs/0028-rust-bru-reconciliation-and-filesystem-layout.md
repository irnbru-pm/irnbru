# Reconcile Rust bru with IrnBru's protected installer

Homebrew layout and runtime-pinning requirements are superseded by
[ADR 0055](../../adr/0055-versioned-homebrew-kegs.md). Credential-integrated distributions
retain their existing generation rules.


Accepted: preserve the real Rust package manager and broad Homebrew core bottle
resolution. Replace the temporary Swift package CLI. Existing standalone irnbru
package compatibility and migration are not requirements.

## Layout

Original target layout; payload and supplied-default details are superseded by
ADRs 0033/0034 below. Current delivery status is in the
[integration plan](../../Planning/irnbru-integration-plan.md):

```
/opt/bru/bin/                         public command links
/opt/bru/sbin/
/opt/bru/lib/
/opt/bru/include/
/opt/bru/share/
/opt/bru/opt/<package>                active-generation convenience link
/opt/bru/pkg/<package>/<generation>/  complete immutable package tree
/opt/bru/libexec/irnbru/               implementation executables
/var/lib/irnbru/                      protected receipts and transaction state
/etc/<package-specific paths>        runtime configuration, user-managed
/var/<package-specific paths>        runtime data, user-managed
```

Generation identity must bind source, upstream artifact, preparation recipe and
exact dependency generations. Public links may select a current generation;
installed runtime dependencies must not follow mutable active-generation links.
Keep published generations until safe reclamation is separately implemented.
All newly published payloads now use `pkg/`, including gh, AWS CLI and bru; see
[ADR 0033](../../adr/0033-unified-package-store.md). Old directories are retained until an
explicit safe cleanup is implemented. Source-specific receipt validation remains.

Relocate Homebrew prefix `etc` and `var` paths to system `/etc` and `/var`, before
the general prefix mapping to `/opt/bru`. This includes placeholders and literal
build-prefix paths in supported text, Mach-O strings, and links. Apply equivalent
routing to generated configuration and supported hooks when those are integrated.
Do not rewrite unrelated paths or names such as `etcetera` and `variant`.

Some programs assemble paths from the prefix at runtime. Those remain exceptions,
handled through user reports, reproduction and targeted mitigation. They do not
block the general relocation policy. Do not silently add writable compatibility
links or relax sandbox boundaries to mask these exceptions.

Relocation does not authorize writes to system directories. Under
[ADR 0034](../../adr/0034-keg-local-supplied-examples.md), supplied etc/var payloads
stay in each protected generation as `etc.example/` and `var.example/`, with no
prefix-level links. Users may copy them into runtime locations themselves. IrnBru
never installs those payloads into system `/etc` or `/var`, runs setup hooks, or
makes the installed copies writable. Shared-prefix file conflicts still fail.

## Reconciliation

- Retain Rust CLI parsing, catalog resolution, download and preparation code.
- Remove setuid and the old standalone mutation path from the shipped CLI.
- Use an isolated unprivileged preparation account with no write access to
  published installations and no credential authority.
- Keep Swift for the app, approvals, credentials and the small bounded publisher.
- Treat preparation output as untrusted until validated in protected staging.
  A user-supplied manifest/hash alone is not package provenance.
- Select the gh Isotope during resolution, including dependencies and canonical
  aliases. Never fall back to the Homebrew gh bottle when that source is missing.
- Installation approval grants no credential or arbitrary execution authority.

## Incremental implementation

1. Ship the actual Rust bru crate with its integrated entry point, existing
   command normalization and broad read-only resolution. Represent the gh
   override explicitly. Bridge supported initial installs to the existing helper.
   Remove the Swift CLI; unsupported mutations fail without calling the old manager.
2. Extend and test system etc/var relocation in the preparation library. Keep it
   opt-in for the integrated build; existing pinned artifact preparation remains
   unchanged until the new publisher can consume the complete layout.
3. Introduce isolated full-bottle preparation and a publisher-verifiable plan,
   receipts and transactions for arbitrary supported core packages. Route app and
   CLI through that same model. Implement the pkg layout, command linking and
   protected supplied config/data links. Prove a package beyond jq and gh.
4. Adapt upgrades and dependency-generation pinning; retain old generations.
   Services, removal, cleanup and incompatible hooks remain explicitly unavailable
   until their corresponding invariants are proved.

The first three increments have shipped for supported core bottles. Manual
generation upgrades are delivered under [ADR 0036](0036-homebrew-generation-upgrades.md).
Read-only resolution is still not an installation-support claim.
