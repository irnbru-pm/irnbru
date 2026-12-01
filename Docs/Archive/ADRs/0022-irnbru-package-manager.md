# Bring irnbru into av5 as the package foundation

Accepted November 10, 2026. Direction agreed; integration is not implemented.

## Purpose

Build one product called **irnbru**: a package manager with execution control and
secrets management for supported packages. Homebrew core bottles provide the
broad package foundation, installed under protected ownership. Add reviewed
execution and credential integrations gradually, tool by tool. Start with `jq`
and `gh` in one tool-centric application.

This supersedes ADR 0009's deliberately limited package catalog as the long-term
product boundary. It does not enable every Homebrew formula at launch or restore
Homebrew hardening: irnbru manages its own installations, not another package
manager's installations. The immediate integration is limited to `jq`, its
required dependencies, and the existing managed `gh` Isotope.

The existing AWS, SSH Agent, GPG Signing, and Blessed Script features remain.
Remote approvals remain deferred while the single-Mac product is completed.
Apple Silicon, macOS 27, AppKit, minimal Isotope patches, and continued separate
AV4 support remain the baseline.

## One product, separate authority

Reuse irnbru's bottle acquisition, dependency resolution, preparation, and
transaction work. Reuse AV5's helper-owned authorization engine, authenticated
IPC, approval UI, credential custody, and tool-specific gates. Integrate these
through bounded package operations; do not merge installation authority with
credential authority or run arbitrary package code in the credential helper.

A package has one identity and installation lifecycle in the combined product.
Its artifact may be an official Homebrew bottle, a suitable vendor-signed
release, or a maintained Isotope. Source selection is reviewed, not an automatic
fallback. An unmodified Homebrew `gh` bottle must not replace the credential-aware
Isotope while retaining a claim of credential protection.

Keep existing canonical domain terms. Describe each package's independently
verified coverage in its tool page:

- **Protected installation:** ordinary processes running as the invoking user
  cannot modify the managed installation. This does not resist root or kernel
  compromise, establish publisher trust, or confine the running program.
- **Execution control:** the specifically reviewed execution paths pass through
  an Authorization Gate. Coverage must name its boundary; a gate on one launch
  path alone does not prevent direct execution. General execution commands are
  not implemented (see ADR 0044).
- **Secrets management:** supported credential operations use the tool's existing
  Authorization Gates and Secret Custody. Installation grants no credential
  authority. A signed interpreter does not authenticate code it loads.

`jq` initially supplies protected installation only. `gh` supplies protected
installation and its existing credential-use controls. Neither demonstration
claims a new general Execution Gate. Broader execution control remains a product
goal whose enforcement design must be proved separately for each integration.

## Preserve the stronger lifecycle boundary

AV5 uses root-owned generations; irnbru currently uses a dedicated package
account and a different privileged entry point. Decide and document one
publication-authority model before integrating privileged operations. Do not
implicitly give either component additional access to credentials or the rest
of the filesystem. Preserve caller authentication, verified-input binding,
confined preparation, and fail-closed authorization.

ADR 0016 remains the minimum update invariant: never rewrite or delete published
generations, retain old generations, and keep removal and cleanup disabled.
Extending this to bottles must preserve the dependency closure a running
executable actually loads. Keeping an old keg is insufficient if its paths still
resolve through mutable shared `opt` links. Packages that cannot meet the
boundary stay unsupported; their updates stay disabled until proved safe.

irnbru's existing AV4 integration and recovery controls are not the new product's
security contract. Review its enrollment, protocol, enforcement markers, and
recovery bypass explicitly before reuse. AV5 helper loss must not silently permit
package mutations. Do not introduce AV4's persistent History requirement into
AV5 or modify the shipped AV4 behavior.

## Naming and migration

The intended product name is irnbru, with `bru` as its package CLI. The AV5
checkout is the integration host. Code import mechanics and release packaging
are implementation decisions recorded in the first increment.

Do not change bundle IDs, signing identities, Keychain access groups, service
names, existing prefixes, or stored policies as a cosmetic rename. Each needs
an explicit compatibility and migration plan. Keep existing installations
operational and separate during development; never adopt their state silently.

## Delivery

Follow the [irnbru integration plan](../../Planning/irnbru-integration-plan.md). Each increment
ends with focused checks, a runnable demonstration where applicable, and a
commit. Reconcile shared architecture and version-scoped claims before changing
implementation boundaries. This ADR records future direction, not shipped
security coverage.
