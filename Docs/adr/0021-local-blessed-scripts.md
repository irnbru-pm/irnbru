# 0021: Local Irn Scripts and optional re-exec

Accepted for the AV5 local-first implementation.

The canonical [domain language](../../../av/docs/domain-language.md),
[architecture](../../../av/docs/architecture.md), and
[positioning](../../../av/docs/positioning.md) apply, with the AV5-specific
manifest rules recorded in canonical ADR 0081. There is no AV4 authority migration.

`av bless PATH` reviews the complete script and, when replacing a Blessing,
changed lines. The helper stores canonical path, exact contents, parsed Script
Declaration, revision, and explicitly requested Launcher Endorsement in its
private Data Protection Keychain. `--endorse-launcher` binds the nearest eligible
Verified Launcher's designated requirement and runtime protection to this exact
Blessing. Blessing the same bytes again returns immediately. Review of changed
bytes identifies the launcher endorsements that carry over to the new revision.
`av unbless PATH` and the app's Irn Scripts page revoke the same record.
Review and execution approvals use this Mac's existing biometric setting.

AV5 requires a capabilities declaration. An empty declaration forces later gated
operations to Approval Required; explicit inheritance retains ordinary context
policy. Otherwise, capabilities authorize only recognized operations within every
observable enclosing script's ceiling. Explicit gate denials always win. Temporary
grants cannot bypass a ceiling. Credential creation/deletion remain separate
approvals. SSH capabilities name an exact per-key gate; GPG permits local signing.
No generic Secret injection or arbitrary execution gate is introduced.

The signed, hardened, unentitled bundled CLI communicates with the helper over a
separate authenticated XPC service. The helper independently reads the script,
validates its Blessing, captures original execution ancestry, and obtains any
required human approval before returning the exact reviewed snapshot. The CLI
resolves `/bin/sh` to its allowlisted system-selected Apple shell (preserving sh
invocation mode), then starts that shell suspended with an anonymous read pipe at
fd 3, closes other
nonstandard descriptors, and removes shell startup/function-injection variables.
Only the CLI owns the pipe's writer. Before activation the helper verifies the
runner's live identity, original child relationship, child execution identity,
Apple signature, exact interpreter invocation, unchanged Blessing, and unchanged
machine authentication revision. The CLI then feeds only the returned bytes.

The CLI is ancestry, never a Verified Launcher. A memory-only registration binds
that live runner and interpreter to the Blessing. Gate requests must contain that
exact interpreter in their original ancestry. Nested explicit ceilings intersect.
Revocation, changes, disconnection, changed execution identity, or stale context
invalidate automatic authority. An interpreter replaced by `exec` (including shell
tail-call optimization) requires Approval for subsequent gated operations rather
than inheriting the old execution identity. Checks run again immediately before credential release and
after asynchronous AWS issuance/SSH or GPG signing. A signed runner still in the
chain but lacking registration requires ordinary human approval, including after
helper restart. Forging or inheriting `AV_RUN` establishes no authority.

`AV_RUN=1` is only a recursion hint for an optional ordinary-shebang re-exec guard.
Without AV, such a script runs normally. Once it execs AV, denial/failure stops it;
there is no fallback. Explicit `av run` creates an independent nested scope; the
inherited environment hint alone does not. Neither mechanism controls ungated
execution or follows detached children after their original ancestry is lost.

This increment supports `/bin/sh`, `/bin/bash`, and `/bin/zsh` without shebang
arguments. They execute `/dev/fd/3`; `$0` therefore names that snapshot.
`AV_SCRIPT_PATH` and `AV_SCRIPT_DIR` provide the original location for scripts that
need it. Sourced files, PATH resolution, arguments, and other external inputs are
not authenticated by a script Blessing. Review must consider those inputs.
No canonical-path execution exception is offered. The complete stored record is
bounded to 1 MiB. Full review must open before any approval action is available;
compact cards expose Review/Deny, never blind approval. Remote review is deferred.

The CLI is bundled with the helper; local development exposes it through
`build/bin/av`. Administrator-owned CLI publication is a separate distribution
step; this increment does not replace AV4's command or modify the system PATH.
