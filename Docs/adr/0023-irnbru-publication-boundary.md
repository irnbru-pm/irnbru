# Reuse irnbru preparation with AV5's root-owned publisher

Update: [ADR 0028](0028-rust-bru-reconciliation-and-filesystem-layout.md)
reconciles the Rust CLI and defines the target filesystem layout.

Update: [ADR 0025](0025-irnbru-prefix-and-shared-installation.md) moves the
managed prefix to `/opt/irnbru` with explicit user-run reset and a distinct
installer service. Paths below record the original implementation.

Status: selected for stage-one integration, November 10, 2026. Publication of
bottles remains unimplemented and disabled. Extends ADRs 0012, 0016, and 0022.

## Decision

Keep AV5's root-owned publication model and unprivileged credential helper.
Reuse irnbru's catalog, resolver, bottle checks, extraction and relocation work
as unprivileged preparation where individually reviewed. Do not install its
setuid `bru`, account-transition machinery, service manager, or AV4 gate client.
This avoids a second owner and privileged mutation API for the same packages.

The present executable, `irnbru-plan`, only fetches metadata and emits diagnostic
JSON for `jq` and its reviewed `oniguruma` dependency. It has no install subcommand,
IPC connection, extraction, hook execution, package-state writes, or command-link
publication. A plan is neither an Approval nor a trusted generation receipt.

## Next-stage operation contract

The helper will authorize an exact, bounded install plan: requesting live peer,
package/source identities, artifact digests and lengths, dependency closure,
prepared-tree manifest, destination and expected current state. Publication must
revalidate those inputs independently and reject changed state. The preparation
output is untrusted input; do not trust its paths or manifest merely because the
helper supplied them. Stage two must define how reviewed metadata and artifact
provenance become a publisher-verifiable candidate before adding this IPC method.
No arbitrary URL, script, destination, or filesystem-operation API is authorized
by this design.

Only the authenticated helper may request publication. It retains human Approval
and live-request binding; missing, incompatible, or disconnected helpers deny
mutations. Installation authority must not reach Secret APIs. No AV4 protocol
fallback, detection-dependent opt-out, `av-disabled` marker, or persistent History
requirement is inherited from standalone irnbru. Recovery may repair service
availability, but does not create a second installation authorization path.

Prepare without publication privileges, confine any reviewed package hooks,
then copy and verify into root-owned staging with descriptor-relative filesystem
operations. Publish complete immutable generations. Preserve active installations
on failure and retain published generations even after failed activation.
No removal, cleanup, in-place reinstall, or shared mutable dependency relinking.

The proposed new bottle namespace is `/opt/av/av5/bottles`; stage one does not
create it. Staging tests use temporary directories. Existing `/opt/bru`, Homebrew,
AV4 and AV5 tool paths are not adopted. Stage two must verify actual bottle
relocation into this prefix and immutable dependency-generation paths; the
resolver's pourability check alone is not proof of runtime compatibility.

## Common package record

Use the following logical fields across bottle and Isotope sources; implement
only fields needed at each stage rather than replacing working receipts now:

- Stable tool identity (`jq`, `gh`), independent of display name/version.
- Explicit source (`homebrew/core` bottle, reviewed vendor release, or Isotope),
  artifact version, upstream digest, size and platform/bottle tag.
- Prepared generation's manifest digest and exact dependency-generation IDs.
  Upstream archive digest and relocated-content digest are different facts.
- Active generation and retained generations, derived from protected receipts.
- Reviewed coverage: protected installation, specific Execution Gates, and
  supported credential gates. Coverage comes from reviewed integration code,
  never arbitrary upstream metadata or package names.

The planner emits candidates and dependency names only. It does not invent
installed/active state, generation IDs, or execution/credential eligibility.
`gh` continues using the existing Isotope and signature requirements until the
common lifecycle explicitly supports them. Old receipts remain authoritative for
existing AV5 installations; no inference of trust from a matching name or path.

## Alternatives and limits

The dedicated irnbru account offers narrower-than-root package ownership but
would add a second privileged entry point and require adapting AV5's established
receipts and publication checks. Retaining the existing bounded publisher is the
smaller integration. Root authority remains dangerous: no network parsing,
archive extraction, package-provided execution, or generic command interface may
be moved into it as a shortcut.

Immutable generations must cover libraries and runtime resources, not merely
executables. Standalone irnbru's mutable `opt` links and lifecycle operations are
not a valid implementation of ADR 0016. Update/removal integration stays disabled
until the dependency-closure proof in the delivery plan is complete.
