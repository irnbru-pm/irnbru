# Protect catalog installations with narrowly scoped root authority

Update: [ADR 0016](0016-immutable-generation-updates.md) supersedes the launch-exclusion requirement for updates. Published generations are retained; removal and cleanup remain disabled.

Use root-owned, versioned installations under `/opt/av` for the limited av5
catalog. Ordinary user processes cannot modify published installations. Keep
the menu bar helper and main app unprivileged; a separate `automic:vault` user
is not required for the MVP.

A small privileged installer accepts only bounded catalog install, update, and
remove operations. Authenticate its caller and validate the exact authorized
operation, package identity, inputs, and destination. Do not expose arbitrary
commands or filesystem writes. Installation authority grants no credential
authority.

Download and prepare artifacts without privilege. Verify artifacts before
publication and ensure the privileged operation consumes those verified inputs
without substitution. Publish a complete generation, preserving the prior working
installation on failure. Refuse updates and removal while the managed tool is
running, including protection against launches racing replacement. Do not run
package-provided code with publication authority.

Implementation must validate staging, path traversal and symlink handling,
ownership, publication atomicity, and running-tool detection. These protections
target ordinary-user modification and do not claim resistance to root or kernel
compromise. Reconcile shared architecture documentation before implementation.
