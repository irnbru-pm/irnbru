# Reviewed dependency transitions during installation

Homebrew layout and runtime-pinning requirements are superseded by
[ADR 0055](../../adr/0055-versioned-homebrew-kegs.md). Credential-integrated distributions
retain their existing generation rules.


Installing a new package may require new generations of dependencies that are
already installed. Previously initial installation rejected every such public
link change, making common dependency graphs impossible to install without a
manual sequence of upgrades.

Use the existing upgrade transaction for dependencies of a new installation.
The requested package still cannot be replaced by `install`; use `upgrade` for
that. Every already-installed dependency is verified against its protected
receipt and included in the review's previous versions/generations and exact
old/new link state. The same plan digest, connection binding, cancellation, running-tool
checks, atomic journal and crash recovery apply. No path outside the reviewed
dependency closure is eligible. Unrelated or modified links still fail closed.

The helper displays previous and proposed dependency generations before approval,
including same-version rebuilds. Old generations remain intact so other packages'
pinned dependency paths continue to work. The change grants no automatic
installation authority and does not relax the worker's confinement.

Recovery accepts previous dependency generations for initial installations,
while still rejecting a previous requested-package generation unless the
operation was explicitly an upgrade. This extends ADR 0036's transaction model
and is required by the Node integration in ADR 0038.
