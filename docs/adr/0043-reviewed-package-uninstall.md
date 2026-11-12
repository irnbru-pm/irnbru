# Reviewed package uninstall without generation deletion

Status: proposed implementation plan, November 12, 2026. Not shipped.

This proposes a narrow revision to ADRs 0014 and 0016: allow removal of an
active installation’s public links while retaining every published generation.
Generation deletion, garbage collection and execution revocation remain disabled.

## User contract

`bru uninstall FORMULA...` (existing alias `bru un`) requests a reviewed removal.
The first increment supports Homebrew bottles; the second adds gh and AWS through
their verified installation receipts. Removing bru itself requires a separate
product-uninstallation flow and is rejected here. No force, purge, autoremove or
ignore-dependencies option initially.

Remove only public links owned by the selected active receipts, including opt
links. Keep payloads, immutable relocation aliases, receipts, dependency
installations, Secrets, Authorization Policies, and user-managed configuration.
The review and CLI result explicitly say protected files remain on disk; this
operation does not reclaim their space. Retained executables can still run by
absolute path and remain subject to existing credential policy. Uninstall is
neither credential revocation nor a system-wide execution block.

Refuse while selected tools are observed running; never stop them. The check is
best effort. A launch racing removal may fail to resolve a public path or execute
the retained generation. Safety must not depend on a process scan proving absence.

## Plan and authority

The Rust CLI only validates names and submits a request over the existing signed
IPC path. The privileged Swift installer derives the concrete plan from protected
local receipts and links; no network resolution or preparation worker is needed.
The menu helper owns Approval. The standalone Rust Manager.uninstall is not used.

Validate all requested names before mutation, deduplicate them, and review one
batch. Already-absent packages are reported as no-ops (exit zero); malformed or
unmanaged state is an error, not absence. An entirely absent request needs no
Approval. Reject active dependents outside the removal set, listing them. Do not
implicitly expand the set or remove orphaned dependencies. Retained generations
and their pinned dependency targets remain intact even when both packages are
removed from the active installation.

Bind Approval to operation, requester connection, exact receipt identities,
expected link targets, selected package set and relevant dependent state. Under
the publisher lock, recheck those facts before committing. Unknown links,
redirected ancestors, changed receipts or changed dependency state fail closed.
Remove only exact owned symlinks; never recursively delete directories.

Reuse the durable transition/recovery mechanism with an explicit removal
operation and versioned journal. Persist the approved plan before the first unlink;
recover by rolling that same plan forward. Recovery accepts only the recorded old
target or an already-removed link, never a replacement target. Inventory reads
recover the transaction first. Cancellation or disconnect before commit changes
nothing; after commit, recovery completes the approved removal. Multi-link
publication is recoverable, not an atomic filesystem-wide transaction.

## Lifecycle hooks

Do not evaluate upstream Ruby or invent commands from it. Use only trustworthy
lifecycle information bound to the installed artifact. Show supported generic
manual caveats, including the exact command only when its invocation is known;
never silently execute uninstall scripts. Unknown required lifecycle work blocks
removal with an actionable explanation. Missing metadata must not be interpreted
as proof that no hooks exist. Establish the installed-receipt metadata contract
before enabling packages with lifecycle requirements. No container-specific path.

## Delivery and checks

1. Add the local removal plan, dependency checks, versioned journal and recovery
   in AV5Installation. Test temporary protected stores before exposing IPC.
2. Connect PackageIPC, PackageServer, BottleInstallationClient and AV5Installer;
   add integrated Rust CLI handling/help. Reuse the package review UI with a
   removal action and retained-files explanation. Packages refreshes on success.
3. Exercise jq installation → canceled removal → approved removal → reinstall.
   Test batch dependencies, already absent, running processes, stale Approval,
   disconnected callers, malicious links and crashes after each journal/unlink
   boundary. Confirm retained aliases and lazy-loaded dependencies still resolve.
4. Add gh/AWS receipt adapters and verify removal preserves Secrets and policies,
   then reinstall through their normal reviewed paths. Protect bru itself.

Reinstall resolves through the normal installation path, verifying any reusable
retained generation in full. Upgrade of an inactive package reports not installed.
Neither uninstall nor reinstall silently reactivates an arbitrary retained version.
Actual disk reclamation needs a separate design for safe generation deletion.
