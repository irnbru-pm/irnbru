# 0048: Approve resolved bottles before preparation

Accepted 2026-11-15. Supersedes the prepare-before-review ordering of ADRs 0029/0030.

The isolated worker resolves and validates the exact Homebrew dependency graph,
then pauses before downloading bottles, extracting files, relocating or executing
reviewed installation scripts. The helper shows versions, bottle checksums and
lifecycle notices immediately after resolution. Public paths and generated content
cannot be shown yet; the review describes the protected destination instead.

The daemon binds the resolution, operation, installed inventory, connection and
one-use job to the approval digest. After the helper's normal review and
configured authentication, the daemon consumes that approval and sends one byte
over a private inherited socket to release the same worker. There is no
worker-writable approval file and no second metadata resolution. The child closes
the inherited parent endpoint. EOF, cancellation, disconnect or timeout fails
closed.

Before publication the daemon compares every prepared package's name, version,
bottle URL/checksum/tag, metadata checksum, dependency names and notices against
the approved resolution. The existing manifest, dependency-generation, path,
content verification and running-tool checks remain. Inventory changes during
review/preparation require a new review. Publication still binds the exact final
manifest and public-link state, but that manifest is now derived after human
approval of the exact catalog inputs and confined preparation recipe.

This deliberately changes what is approved: exact source artifacts and permitted
preparation, not a precomputed list of generated files. The worker remains
isolated, and generated public paths remain subject to the existing allowlist and
collision checks. Scripts remain exact-content reviewed exemptions. Uninstall
continues to review its existing protected receipts and concrete public links.

No download cache, generation reuse or parallel download work is included here.

## Preflight and operation presentation (2026-11-17)

The helper opens one operation window before contacting the installer. It shows
preflight/resolution progress, then the bound review, configured authentication,
preparation progress and any failure in that same window. Cancel before approval
closes the connection and stops the request quietly. Once approved, the window
stays open until completion or failure; it does not promise rollback during
publication. No progress message grants authority or replaces validation.

The privileged installer checks the requested installed upgrade before starting
resolution. After resolution, and again before releasing the worker, it checks
installed members of the entire dependency closure: protected receipts, supported
layout, existing managed links and running processes. A missing requested upgrade
fails before resolution. A process inspection failure also fails closed. Checks
are conservative across the closure because even same-version packages can gain
a new generation during preparation. These checks do not hash entire installed
payloads; existing content validation still runs before publication.

A further preflight runs before sealing prepared files. The final locked
running-process, identity, inventory, public-link and content checks remain: a
tool can start or installation state can change after early checks. New path
collisions, downloaded checksums, generated files and relocation results cannot
all be validated before preparation and remain later failure conditions.

Worker progress is bounded, best-effort display data delivered through the
existing authenticated installer connection. It has no role in approval binding.
