# Pinned irnbru source

`irnbru/` started as a `git archive` of the local irnbru repository at
`c5292391e31a59c650ad76e0d56ff7880ecaedc2` (November 10, 2026 import).
That repository had no configured remote. The snapshot is committed here so a
clean checkout does not depend on a sibling checkout or an unpublished remote.

Keep its licenses, attribution, `UPSTREAM.md`, and original documentation. The
upstream documents describe standalone irnbru, not IrnBru's integration contract.
Do not run its standalone installer or ship its setuid worker. The integrated
feature builds the actual Rust CLI against IrnBru's bounded package service.

Local patches now add the integrated CLI entry point, explicit gh source override,
and opt-in system etc/var relocation. See ADR 0028 in the parent docs.
`irnbru-files.sha256` remains the pristine import baseline, not a checksum of the
patched tree. Review local changes against that baseline when updating upstream.
Update this snapshot only by recording a new source revision and reviewing the
source delta. `irnbru-files.sha256` records this import's file contents.
