# 0047: CLI upgrade-all uses reviewed package operations

Accepted 2026-11-15.

Bare `bru upgrade` discovers outdated installed Homebrew packages, including
implicit dependencies, and installed managed GitHub/AWS packages. It checks the
complete set before starting, stops on discovery errors, and executes sequentially,
stopping on cancellation or failure. Already-current dependencies can be skipped
by the existing helper checks after an earlier upgrade changes them.

The signed package XPC interface gains read-only managed-package state and a
reviewed managed-package upgrade operation. It does not expose the main app’s
unreviewed publication method to the CLI. The helper selects the current reviewed
catalog candidate and installed digest itself, presents the exact candidate for
approval, applies the existing authentication policy, and checks connection and
approval-policy revision before publication. The installer still validates the
expected previous generation and running-tool constraints. No credentials or
policy editing methods become available to the CLI.

CLI discovery is advisory. It neither authorizes publication nor supplies an
artifact or digest for the managed upgrade. No-argument upgrades never install
an absent managed package. Same-version managed integration updates are detected
by digest, just as in the app.
