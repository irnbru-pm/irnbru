# Homebrew upgrade validation

November 11, 2026. Implements [ADR 0036](adr/history/0036-homebrew-generation-upgrades.md).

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

## Signed live verification

Installed `/Applications/IrnBru.app` and refreshed `/opt/bru/bin/bru` after
administrator authentication, then registered the updated daemon. Strict deep
signature verification passed. No Homebrew packages changed during setup.

- `bru upgrade tinyproxy` prepared a new generation and showed the exact review.
  Canceling returned a cancellation error and left all 168 recorded public links
  unchanged.
- Selecting tinyproxy in Packages enabled Upgrade; the toolbar prepared the same
  candidate through the app management interface. Approving activated it and
  returned the Packages view to its normal eight-package inventory.
- This was a same-upstream-version generation replacement (1.11.3), not a
  claim of testing a newer upstream release. Previous generation
  `e52b6d008832dfd859a15e3b4a2abf5423e6809cfdb25029702883d0eca3c9b5`
  remains; active generation is
  `ed8ed389a10c5527ddc7476772be5db47b00f06fffc3bcda56b89df8a779f42f`.
- Exactly the eleven reviewed tinyproxy links changed. Other recorded package
  links were untouched. Both generations remained root-owned and inaccessible
  for ordinary-user writes. Their keg-local example configuration remained;
  no prefix-level etc/var directories or activation journal remained.
- `/opt/bru/bin/tinyproxy -v` reports 1.11.3. Repeating the CLI upgrade reports
  that tinyproxy and its dependencies are already current, with no approval or
  publication. That original validation used exit status 1 for the informational no-op;
  the subsequent correction was live-verified with `/opt/bru/bin/bru upgrade
  tinyproxy` returning the same message and exit status 0 without approval or
  publication. All 60 installation tests pass after that correction.

Live activation covered one package. Multi-generation dependency retention,
running-tool deferral and interrupted recovery are covered by the automated
publisher/native tests above; a broader live dependency upgrade remains useful
release regression coverage.

The installed Packages toolbar now has Refresh and Upgrade only. Live clicking
Refresh changed all six Homebrew rows from Not checked to Up to date and reloaded
the eight-package inventory; there is no separate Check for Updates button.
