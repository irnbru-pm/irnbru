# Pinned irnbru source

`irnbru/` is an unmodified `git archive` of the local irnbru repository at
`c5292391e31a59c650ad76e0d56ff7880ecaedc2` (November 10, 2026 import).
That repository had no configured remote. The snapshot is committed here so a
clean checkout does not depend on a sibling checkout or an unpublished remote.

Keep its licenses, attribution, `UPSTREAM.md`, and original documentation. The
upstream documents describe standalone irnbru, not AV5's integration contract.
Do not run its installer or ship its privileged CLI as part of AV5. Stage one
uses only catalog resolution and bottle-policy code from the `bru` library.

AV5-specific integration lives in `Tools/PackagePlan`; no vendor patches exist.
Update this snapshot only by recording a new source revision and reviewing the
source delta. `irnbru-files.sha256` records this import's file contents.
