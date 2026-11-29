# Package CLI and PATH setup

The privileged helper now publishes a verified hardlink or copy of the bundled
CLI at `/opt/bru/bin/bru`. The app requests a refresh on launch. See
[Command-line installation](../../development.md#command-line-installation).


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

Enabling the privileged helper now includes PATH setup. The helper publishes the
verified CLI and writes `/opt/bru/bin` to `/etc/paths.d/bru`. New login shells
pick up the entry according to their existing PATH order. The app refreshes both
on launch after the helper is enabled.
