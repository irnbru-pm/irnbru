# Read-only Homebrew update checks

Packages has one native Refresh toolbar action that fetches
current Homebrew core metadata and reload protected installed inventory and
reviewed-tool update state. Internal inventory refreshes do not fetch metadata. Neither action approves or publishes a
package, changes update policy, or retrieves a protected Secret.

The menu helper launches the app's signature-verified bundled Rust client with
one fixed read-only command. The client reads inventory through the existing
package IPC service and reuses the Homebrew metadata client and package-version
comparison. The main app receives display results through its management IPC.
No caller-supplied URL, executable, command arguments or manifest is accepted by
this new helper method. Network metadata is informational, never installation
provenance or approval authority.

Metadata fetches retain HTTPS, no redirects, response-size limits and timeouts.
Checks are bounded to 512 installed bottles, eight concurrent requests and a
60-second batch deadline. The helper bounds output and terminates an overlong
client. A failed formula gets its own failure result without hiding successes.
Disabled formulae remain discoverable even though publication rejects them.

Compare upstream versions plus Homebrew revisions using the existing Rust
comparison rules. Existing receipts do not retain Homebrew version_scheme, so a
different remote version with a nonzero scheme is described as a version change,
not confidently ordered as an upgrade or downgrade. Same-version bottle rebuild
detection and Homebrew upgrade publication are outside this increment.

Results are in-memory and matched to the installed version. Internal inventory refresh does not
silently perform another network check; explicit toolbar Refresh does. Failures are never displayed as up to
date. GitHub CLI and AWS CLI retain their existing reviewed-catalog checks and
publication policies.
