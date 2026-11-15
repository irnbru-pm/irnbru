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
