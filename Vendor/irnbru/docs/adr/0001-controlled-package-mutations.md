# Restrict package mutations to a controlled interface

Installed package contents must be immutable to the invoking user through ordinary filesystem access; `bru` is the supported interface for controlled modifications such as installs and updates, using the dedicated `irnbru` identity. The invoking user must be a macOS administrator to request these modifications, but another process running as that user may invoke `bru`: the guarantee restricts what modifications are possible, not which process expresses the user's intent. Automic Vault provides optional approval controls; without it, no additional interactive approval is required by this policy.

This boundary does not claim protection against root or an administrator deliberately exercising separate elevated privileges. The exact privileged mechanism remains undecided.
