# Exec-only packages and user execution

`bru exec` / `bru e` install missing bottles without activating public prefix links.
Internal `opt` links remain because bottles embed those paths. Public activation
is recorded separately in package state; old records default to public. Explicit
install promotes packages, while upgrades preserve their activation mode.

Optional `+FORMULA` inputs augment the command's package environment. Bare commands
use Homebrew's executable index and provider preference. A path or `--` permits
ordinary user commands. Package versions are shared with normal installation;
this feature does not create a second version store.

Privileged work keeps the existing sanitized environment and sandboxed hook
workers. Only the final user process receives inherited environment values plus
package paths, after dropping the package UID/GID. The process replaces bru so
terminal behavior, exit status, and signal handling remain native. Manager locks
and the async runtime are dropped before this transition.

AV approves missing-package installs through its existing positive install catalog.
It does not grant or gate arbitrary execution through this feature. With no
missing packages, execution requires no AV request. Core hooks still have shared
`etc` permissions; exec-only activation itself publishes only internal `opt` links.

See [execution environments](../exec.md) for the interface and compatibility limits.
