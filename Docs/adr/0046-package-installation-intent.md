# 0046: Retain explicit package installation intent

Accepted.

The Packages filter must distinguish packages requested by the user from packages
installed only to satisfy dependencies. Dependency relationships alone cannot do
this: a requested package can also be another package's dependency.

The privileged helper maintains `/opt/bru/.explicit-packages.json`, a protected,
atomically replaced set of package names. Initial migration infers explicit names
from active receipt graph roots. This inference is imperfect; **Keep Listed** in
the package context menu corrects it. Isotopes remain visible independently.

A successful install records only the requested package. An explicit install of an
already installed bottle promotes it without fetching, preparing or publishing
anything. Upgrades preserve intent, including upgrades requested directly or by
Upgrade All. Uninstall removes intent, and a subsequent install records it anew.
Initialization precedes transaction commit; intent changes are replayed before
activation/removal journals are deleted, so interrupted transactions recover both
links and intent. Immutable receipts and generation identities are unchanged.

Keep Listed uses the existing code-signing-authenticated management and installer
XPC channels. It validates the package name and its active protected receipt and
cannot install an absent package. No approval is required for this display-only
metadata change; it grants no execution or credential authority. Intent must not
be used as authorization or as permission to delete orphaned packages.

Inventory exposes explicit names. The default filter hides implicit bottles;
missing intent metadata falls back to the old graph filter for compatibility.
With no table selection, Upgrade operates on all outdated packages, including
hidden dependencies. With a selection, it operates only on selected outdated
packages. The toolbar badge counts that same target set; selecting only current
packages disables Upgrade. Refresh and sorting preserve selection by package name.
