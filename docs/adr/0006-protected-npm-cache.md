# Protect the npm and npx cache

Status: deferred v6 proposal under ADR 0009. Not an av5 launch requirement.
See [the current launch scope](0009-av5-launch-scope.md).

The npm/npx Isotope uses an av5-owned cache under `/opt/av`; the exact subpath is
undecided. Cache contents are immutable to ordinary user processes. npm/npx may
modify them only through a controlled, narrowly scoped path. This extends
protected storage beyond global tools to cached package installations, preserving
the installed content without introducing a general permission to run it.

Installing packages into the execution cache requires the same resolved-plan
authorization as other npm installations. Installation policy supports Verified
Launcher rules and defaults to Approval Required under
[ADR 0007](0007-separate-installation-and-execution-policies.md).

Under [ADR 0008](0008-focus-on-credential-use-and-installation-integrity.md),
running an already-installed cached package
does not require general execution Approval in this increment. Supported Secret
Use remains separately authorized at its own gate.
Neither package scripts nor the launched command may inherit general cache-write
authority. Download staging before Approval remains permitted; downloaded bytes
are not automatically authorized executable cache installations.

A small setuid helper constrained by a sandbox profile is a candidate mechanism,
not a settled implementation. Compare it with existing privilege mechanisms under
[ADR 0005](0005-minimal-isotope-patches.md) before choosing the smallest complete
design. A writable cache-wide sandbox alone would not preserve the requirement
that an operation cannot modify unrelated installations. The distinction between
download-cache bookkeeping and installed executable trees, maintenance authority,
execution identity, and exact sandbox scopes still require investigation.

Installation authorization covers the managed npm/npx installation path. Cache
protection neither grants credential authority nor prevents direct invocation or
copying of readable cached code. Supported Secret Use remains subject to its own
gate; machine-wide execution control is outside this increment.
