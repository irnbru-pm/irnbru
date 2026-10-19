# Protect the npm and npx cache

The npm/npx Isotope uses an av5-owned cache under `/opt/av`; the exact subpath is
undecided. Cache contents are immutable to ordinary user processes. npm/npx may
modify them only through a controlled, narrowly scoped path. This extends
protected storage beyond global tools to cached package installations.

Installing packages into the execution cache requires the same resolved-plan
authorization as other npm installations. Execution through npm/npx is separately gated,
including subsequent runs of an already-cached package. Each execution defaults
to fresh Approval, with Authorization Policy controls tied to Verified Launchers
using the existing gate and live identity model. A cache hit is not authority
to execute. Launcher-specific policy may authorize execution without another
human Approval, but permission to execute does not grant installation or
cache-write authority. Installation policy also supports Verified Launcher rules;
both policies default to Approval Required, with distinct gate identities,
policy records, and UI controls under
[ADR 0007](0007-separate-installation-and-execution-policies.md).

When installation is needed, both policies must authorize the operation. One
approval window may cover the resolved installation and requested execution
while keeping their decisions separate. This does not authorize later executions.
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

This gate covers the managed npm/npx path. It does not yet promise to prevent
direct invocation or copying of readable cached code; machine-wide execution
control remains separate, deferred work.
