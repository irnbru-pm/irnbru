# Keep Automic Vault enforcement enabled when Vault is unavailable

Automic Vault integration is optional until enabled. Once enabled, installs and updates require a functioning AV integration and its required approvals; removing or breaking AV must not silently disable enforcement.

When enabled, AV approval is required for installs, upgrades, uninstalls, and service start, stop, and restart operations, including explicit activation of staged service updates. Read-only commands and cleanup of unreferenced downloads are exempt. Missing or broken AV blocks operations requiring approval.

Recovery requires a deliberate, documented administrative action outside `bru`, which continues to reject root execution. The enforcement setting must not be removable or disableable by an ordinary unelevated caller; its storage, activation mechanism, and exact recovery command remain to be designed.
