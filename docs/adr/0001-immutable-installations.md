# Installations require explicit escalation to change

av5 owns its installations and their lifecycle. It does not establish protection
by adopting, wrapping, or hardening another package manager's installation.

Globally installed tools managed by av5 must be immutable except for explicit
escalation, so ordinary execution cannot silently change the managed tools.
The managed npm/npx cache is also protected under
[ADR 0006](0006-protected-npm-cache.md). Project dependencies and other user-local
installations are outside this immutability requirement. This constrains installation
and update mechanisms: changes require explicit escalation rather than ordinary
write access.

Escalation authorizes one exact change, not a temporary unlock of managed
installations. Unrelated installations remain protected throughout;
package-provided code never inherits general installation write authority.

Initially, every installation change requires fresh human Approval for that
exact change. Durable policy cannot authorize installation changes automatically;
support for such policy is deferred. Approval authorizes the change, while the
write authority used to perform it remains limited to that change.

The first increment supports global package installation, upgrade, and uninstall,
each with fresh Approval. A failed upgrade must preserve the previous working
installation; failure must not leave a partially replaced global tool.

A global installation that would replace a command exposed by another installed
package must abort and identify the conflict, preserving the existing command.
The conflicting package must be explicitly removed before replacement; install
Approval does not authorize taking over another package's command.

Install Approval binds a resolved installation plan, including selected package
versions, dependencies, destination, and exact package inputs. A
changed plan or substituted package input invalidates the original Approval rather
than inheriting its authority. This applies to both local and global npm installs;
it does not make project dependencies immutable after installation.

Preparation may download package metadata and artifacts into staging before
Approval. It must not execute package-provided code or change project files or
protected installations before Approval. Downloading an artifact grants no
authority to execute or install it.

One install Approval explicitly includes package-provided installation scripts,
without a separate script Approval. Those scripts receive no authority to modify
protected installations. Publishing a global installation is a separate,
narrowly privileged step within the same approved operation; the installer must
not run package-provided scripts with publication authority.

The same Approval covers files generated or downloaded by those inputs'
installation scripts for publication within the approved installation destination.
It does not assert that these output bytes were known or reviewed before Approval.
This permits script-produced output, not substitution of the approved package
inputs or expansion of the protected publication destination. Installation
scripts run under the scoped sandbox described in
[ADR 0004](0004-sandbox-installation-scripts.md); Approval does not bypass that
sandbox or establish that script-produced output is safe.

The initial Approval surface is an ordinary Mac approval window, as recorded in
[ADR 0003](0003-initial-approval-windows.md). Enforcement mechanisms remain
undecided. This invariant
does not expand the existing threat model to claim protection against root or
kernel compromise.
