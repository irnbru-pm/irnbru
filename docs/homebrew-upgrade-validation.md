# Homebrew upgrade validation

November 11, 2026. Implements [ADR 0036](adr/0036-homebrew-generation-upgrades.md).

## Verified

- 59 Swift installation tests pass. Upgrade-specific coverage includes retained
  payloads, retired public links, unmanaged conflicts, cancellation/state checks,
  initial-install/upgrade separation, stale review after another upgrade,
  partially completed activation and refusal of unexpected recovery targets.
- A real copied executable running from the protected generation defers an
  upgrade; after it exits the same unchanged-state review can activate.
- A compiled native executable launched after a simulated durable commit delays
  `dlopen` until after recovery changes the public links. It loads the old
  generation's library; a new invocation loads the new generation's library.
- The broader Swift run passed (57 installation, 1 helper, 8 core and 47
  authorization tests before the final two additional recovery/state cases).
- 48 Rust bru library tests pass, including update comparison, bounded catalog
  behavior and existing package preparation/relocation checks.
- A staged Developer ID build passes strict deep code-signature verification.
  Its CLI advertises named-package upgrades and refuses `bru upgrade gh` in favor
  of the existing reviewed tool update controls.

## Pending live verification

The signed build is staged at `build/staged.PXeGeF/IrnBru.app`. Administrator
approval is pending to replace the changed root installer, install the app and
refresh `/opt/bru/bin/bru` in one setup step. This setup does not upgrade bottles.

Still to exercise against that installed build: Packages Upgrade selection and
review, CLI-to-helper-to-daemon upgrade preparation, cancellation/no-op behavior,
and a real candidate activation when a changed candidate is available. The
unit tests establish the publisher and native dependency-retention behavior;
they are not a claim that a live Homebrew upgrade has already been performed.
