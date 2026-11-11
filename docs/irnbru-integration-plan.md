# irnbru integration plan

Status: reconciliation underway. Rust full-bottle preparation and internal
generation sealing, including streaming per-bottle resource limits, are implemented
and tested in temporary prefixes. Isolated jobs, connection-bound approval and
supported initial activation are implemented under [ADR 0030](adr/0030-isolated-bottle-installation-jobs.md),
with live zstd/xz/lz4 installation verified on macOS 27. [ADR 0028](adr/0028-rust-bru-reconciliation-and-filesystem-layout.md)
is the current layout and integration contract. Preserve the Rust bru package
manager, use Homebrew core as the broad source, and override gh with our Isotope.
The earlier two-package Swift CLI is transitional and is being replaced.
Existing standalone installations need no compatibility or migration.

The sequence in ADR 0028 supersedes the narrowly scoped CLI work below. Earlier
stage validation remains evidence for the existing protected publisher, not
proof that every bottle is supported. Package UI integration and generation-safe upgrades remain separate steps.
Supplied etc/var files stay protected under our prefix for users to copy;
system config/data publication is excluded by [ADR 0031](adr/0031-supplied-configuration-and-data.md).

The first useful result is one application that installs `jq` from an official
Homebrew bottle and manages the existing credential-aware `gh` Isotope. Both
have protected installations; only `gh` has credential integration. Neither
needs a new general execution-control feature to ship this milestone.

## 1. Inventory and choose the integration boundary

- Inspect the exact irnbru and AV5 implementation revisions, not just their docs.
  Record what is reused, what is replaced, and existing validation gaps.
- Choose a pinned source-import mechanism into AV5, retaining upstream licensing
  and attribution. Avoid an unversioned runtime dependency on `~/src/irnbru`.
- Record an ADR for the publication identity and bounded package-operation
  interface. Compare AV5's root publisher with irnbru's package-account worker;
  select one model without exposing a generic privileged command runner.
- Define a common package record: stable identity, source and artifact digest,
  version, dependency generations, active generation, and reviewed coverage.
  Reuse existing receipts where possible; display metadata grants no authority.
- Review the existing AV4 `bru` protocol, enrollment and recovery markers. Specify
  the AV5 replacement and explicit coexistence behavior. Reconcile canonical
  architecture/version-scope documentation before implementing new authority.
- Define a staging prefix and command exposure that cannot replace current AV4,
  AV5, Homebrew, or standalone irnbru installations during development.

**Exit:** a reviewed boundary ADR, pinned import/build, and a read-only package
plan for `jq` plus dependencies. No privileged migration or install is enabled.
**Checks:** reproducible build from a clean checkout; existing AV5 checks pass;
malformed/unsupported plans are rejected; existing installed state is untouched.

## 2. Install jq through the protected package boundary

- Reuse the bottle resolver, verified acquisition, relocation, and confined
  preparation needed for `jq` and its exact resolved dependency closure.
- Authorize the concrete installation plan through the AV5 helper. Bind the
  decision to artifact identities, dependencies, destination, and expected state;
  changed plans require a new decision. Installation authorizes no Secret Use.
- Publish complete protected generations and receipts with recoverable activation.
  Do not copy irnbru's uninstall/reinstall mutation paths into the product.
- Keep package code out of publication authority. Review any required hooks;
  do not import broad shared-write exceptions merely for future compatibility.
- Add `jq` to the same Tools sidebar and detail-page model. Show source, version,
  install state, and protected-installation coverage; omit irrelevant gate and
  credential controls. Invoke the installed command normally as the user.

**Demonstration:** approve installation in the app; run managed `jq -n '2 + 2'`;
an ordinary-user write to its executable or installed dependency is refused.
**Checks:** denied/canceled approval, unavailable helper, unauthorized IPC peer,
artifact substitution, archive/link escape, interrupted publication, conflicting
command links, and concurrent installs fail safely. Verify real ownership and
privileged behavior in a signed local installation, not only temporary-prefix tests.
**Boundary:** initial install only; no general execution gate, updates, removal,
or generation cleanup for this new package path yet.

## 3. Put gh on the same package lifecycle

- Adapt the existing signed `gh` Isotope as a source in the common package model.
  Preserve its patches, live Target identity, credential routing, policy, and
  approval behavior. Do not substitute the upstream bottle for convenience.
- Route app and CLI installation/status through the same records and bounded
  operations used for `jq`. Eliminate competing managers for the same package.
- Explicitly recognize the existing AV5 installation, or leave it separate until
  a validated transition is available. Preserve credentials and policy; never
  infer trust from a familiar path or package name.
- Show both tools in one UI: installation for `jq`; installation, credentials,
  and its existing Authorization Gate for `gh`.

**Demonstration:** install/use both tools through the common package interface;
managed `gh` requests a protected credential, allows an approved operation, and
refuses a denied operation. Normal invocation still works without `bru exec`.
**Checks:** existing `gh` authorization regressions, wrong signer/Target,
unsupported artifact source, stale plan, helper outage, and canceled requests.
Confirm package installation approval cannot authorize credential use.

## 4. Prove updates across dependency generations

- Demonstrate that retained executable generations continue loading their
  intended protected dependencies after activation of a newer generation.
  Examine relocated paths and lazy loads, not just executable retention.
- Add candidate discovery and update publication only for packages satisfying
  that invariant. Keep unsupported transitions disabled with a useful reason.
- Preserve approval-free discovery, current automatic-update opt-in rules,
  explicit major/unclassified upgrades, and advisory running-tool deferral.
- Retain all published generations; removal and cleanup remain disabled.

**Demonstration:** a running old generation survives activation of a new one;
new invocations use the new generation. Exercise both `jq`'s dependency closure
and the existing `gh` update path.
**Checks:** racing launches/lazy loads, failed preparation/publication, dependency
substitution, stale approval, policy changes, and crash recovery. No reliance on
process scans to close a launch race.

## 5. Present and ship one local product

- Apply irnbru naming to the app, CLI help, and documentation. Keep `bru` package
  commands and preserve working script commands during the transition.
- Inventory bundle/service IDs, designated requirements, Keychain groups,
  entitlements, prefixes, login items, and embedded paths before renaming them.
  Retain internal identifiers unless a separately validated migration needs a
  change. Branding alone must not orphan credentials or widen access.
- Verify the unified Tools experience, native sidebar/toolbar, approvals,
  installer diagnostics, app/helper restart, and existing AWS/SSH/GPG/Blessing
  behavior. Existing integrations need not be migrated to the new package backend
  in the same increment; their ownership must remain unambiguous.
- Document actual package coverage and unsupported bottles. Preserve standalone
  irnbru and AV4 state; broader user migration remains explicit separate work.

**Exit:** a signed, runnable single-Mac build with `jq` and `gh` demonstrated end
to end, focused regression results, and honest coverage documentation.

## After the first milestone

Expand bottle compatibility and deeper integrations independently. For every new
Execution Gate, first name the protected operations and enumerate direct paths,
interpreter behavior, and bypasses. Prove the chosen boundary before exposing an
execution-control claim. A gate on `bru exec` is only a gate on that entry point.

Do not add machine-wide execution control, npm/npx protections, services, taps,
casks, source builds, or relay work to these increments. They require their own
scope and proofs. Keep Isotope patches minimal and add integrations one at a time.
