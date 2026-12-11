# 0046: Retain explicit package installation intent

Accepted.

The Packages filter must distinguish packages requested by the user from packages
installed only to satisfy dependencies. Dependency relationships alone cannot do
this: a requested package can also be another package's dependency.

The privileged helper maintains `/opt/bru/.explicit-packages.json`, a protected,
atomically replaced set of package names. **Keep Listed** in the package context menu marks a package as explicit. The filter treats installed Isotopes as explicit independently of this set.

A successful install records the requested packages as explicit. An explicit
install can promote an already installed bottle without fetching, preparing or
publishing anything when the package has no variant command selection.
Upgrades preserve intent, including upgrades requested directly or by
Upgrade All. Uninstall removes intent, and a subsequent install records it anew.
Initialization precedes transaction commit; intent changes are replayed before
activation/removal journals are deleted, so interrupted transactions recover both
links and intent. Immutable receipts and generation identities are unchanged.

Keep Listed uses the existing code-signing-authenticated management and installer
XPC channels. It validates the package name and its active protected receipt and
cannot install an absent package. No approval is required for this display-only
metadata change; it grants no execution or credential authority. Intent must not
be used as authorization or as permission to delete orphaned packages. For
variants that can change which public commands are active, **Keep Listed…**
opens the installation review so the user can approve the command changes.

Inventory exposes explicit names. The default filter hides implicit packages
without available updates and packages whose major upgrades are deferred.
With no table selection, Upgrade operates on all outdated packages eligible for
bulk upgrade, including dependencies. With a selection, it operates on selected
outdated packages, including deferred upgrades selected explicitly. The toolbar
badge counts that same target set. Selecting only current packages disables
Upgrade. Refresh and sorting preserve selection by package name.
