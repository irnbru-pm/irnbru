# Package CLI and opt-in PATH setup

Update: CLI setup now symlinks `/opt/bru/bin/bru` directly to
`/Applications/IrnBru.app/Contents/MacOS/bru`. The bundled signature is checked
during setup; no new CLI generations are copied. Existing generations remain
for running processes. Moving or deleting the app breaks the command link.


Update: [ADR 0028](0028-rust-bru-reconciliation-and-filesystem-layout.md)
reconciles the Rust CLI and defines the target filesystem layout.

The user requested `/opt/bru/bin/bru` and macOS `/etc/paths.d/bru` setup.
Provide `bru status [jq|gh]` and `bru install <jq|gh>` in the current shared
package-lifecycle increment. Do not install the standalone irnbru manager or
its setuid/package-account worker alongside the root publisher.

The signed CLI has its own identifier and user-domain Mach service. That service
exports only package state and initial installation. It cannot call the app's
management interface, edit policy, approve requests, or retrieve credentials.
Installation uses the same reviewed catalog and publisher as the app, with an
additional helper-owned review for CLI requests. A matching CLI signature is not
installation approval. Check the candidate, connection and machine approval
revision before publication; installation grants no Secret Use.

The opt-in `scripts/install-cli.sh` elevates setup only. Copy the CLI from the
installed IrnBru app, verify the protected copy's signature, retain root-owned
SHA-256 generations, and expose a stable command link. No setuid bit, worker,
credential migration, or package deletion. Refuse foreign command links and
unsafe ancestors. `/etc/paths.d/bru` affects new login shells without editing
shell configuration; it does not override commands already earlier on PATH.
Re-run setup after updating the app to refresh the CLI's compiled catalog.
