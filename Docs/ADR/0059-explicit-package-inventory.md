# Bound the explicit package list by its encoded size

Accepted December 17, 2026. [Issue #23](https://github.com/irnbru-pm/irnbru/issues/23)

An install can resolve up to 2,048 packages in one transaction. That limit
bounds the dependency graph processed for one request. Applying it to the
cumulative list of explicitly installed packages caused the installer to
commit an activation, publish links and then fail to save package 2,049.
Recovery hit the same failure on every attempt.

Keep the existing 1 MiB read limit on `.explicit-packages.json` to bound the
protected metadata read and decode. Apply it to the sorted JSON bytes before
writing as well. Keep the name validation and uniqueness checks. No format
change is needed.

For a named install, check the union of the explicit list and requested roots
before resolution, including promotions of installed dependencies. Recheck
the actual plan under the installer lock before committing the activation
journal. Recovery validates the resulting list before publishing links.
Upgrading packages leaves their explicit status unchanged.

## Validation

On macOS, the original failure reproduced in a disposable store seeded with
2,048 explicit names. The new tests verified normal installation and reopening
at 2,049 and rejection of an additional name at exactly 1 MiB, including when
the inventory grew after review. No journal or new public link appeared on
rejection.

With `IRNBRU_TEST_LARGE_STORE=1`, the installer published two batches of 1,024
fixture packages. The test simulated interruption after the first public link
for package 2,049, reopened the store, and verified all 2,049 active receipts
and explicit entries and removal of the journal.

Run with `IRNBRU_TEST_LARGE_STORE=1 swift test --filter explicitInventory`.
