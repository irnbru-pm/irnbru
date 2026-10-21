# Installations require explicit escalation to change

Status: narrowed by ADR 0009. Protection of av5-owned catalog installations
remains relevant. The npm resolved-plan, registry-package lifecycle, and script
requirements below are deferred v6 proposals, not av5 launch requirements.
See [the current launch scope](0009-av5-launch-scope.md).

Protected installations preserve the tools and runtimes on which credential
custody and authorized Secret Use depend. This supports the app-style identity
and permission model described in
[ADR 0008](0008-focus-on-credential-use-and-installation-integrity.md).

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

Every installation change requires an Authorization Decision for that exact
change. Installation policy defaults to Approval Required and supports Verified
Launcher rules from the first increment, as specified in
[ADR 0007](0007-separate-installation-and-execution-policies.md). Write authority
remains limited to the authorized change regardless of the decision source.

The first increment supports global package installation, upgrade, and uninstall,
each subject to installation policy. A failed upgrade must preserve the previous working
installation; failure must not leave a partially replaced global tool.

A global installation that would replace a command exposed by another installed
package must abort and identify the conflict, preserving the existing command.
The conflicting package must be explicitly removed before replacement; install
authorization does not permit taking over another package's command.

Installation authorization binds a resolved installation plan, including selected package
versions, dependencies, destination, and exact package inputs. A
changed plan or substituted package input requires a new Authorization Decision
rather than inheriting the original decision's authority. This applies to both local and global npm installs;
it does not make project dependencies immutable after installation.

Preparation may download package metadata and artifacts into staging before
authorization. It must not execute package-provided code or change project files or
protected installations before authorization. Downloading an artifact grants no
authority to execute or install it.

One installation authorization explicitly includes package-provided installation scripts,
without a separate script Approval. Those scripts receive no authority to modify
protected installations. Publishing a global installation is a separate,
narrowly privileged step within the same approved operation; the installer must
not run package-provided scripts with publication authority.

The same authorization covers files generated or downloaded by those inputs'
installation scripts for publication within the approved installation destination.
It does not assert that these output bytes were known or reviewed before authorization.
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
