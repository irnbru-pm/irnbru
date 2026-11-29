# Unified package store validation

Verified locally November 10, 2026, for [ADR 0033](../../adr/0033-unified-package-store.md).

- Installed the signed build from `Build/staged.gGXe9D/IrnBru.app` into
  `/Applications/IrnBru.app`; strict deep signature verification passed.
- Restarted the registered installer and helper. CLI setup copied and verified
  the app's signed client into `pkg/bru`, replacing the old bootstrap link.
- Preserved the old gh command link in `/opt/.bru-pkg-transition.tgy9xhmq/gh`.
  Reinstalled gh through the app's normal installation review; the app reports
  Installed and `gh --version` reports the expected Isotope version.
- `bru list` still reports the existing jq, oniguruma, lz4, xz and zstd generations,
  plus gh. `jq -n '2+3'` returns 5.
- Installed AWS from the app. It reports version 2.39.3 up to date, and
  `/opt/bru/bin/aws --version` successfully launches the vendor binary beside its
  own generation. There is no separate `bin/aws-vendor` link.
- Resolved bru, gh, jq and aws command links into `pkg/`. Their payloads and
  ancestors are root-owned, not group/world-writable; the normal user cannot
  write their executable files.
- 49 installation tests and the helper disconnect regression passed. Coverage
  includes protected directory checks, legacy credential path rejection, reserved
  package namespaces, vendor payload substitution and failed launcher publication.

Old payload directories remain intact; this is not generation garbage collection.
No new credential was stored or live Secret Use approved for this layout test.
