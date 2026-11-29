# Update by switching immutable generations

Accepted by the user on November 5, 2026. This supersedes the strict
launch-exclusion prerequisite for updates in ADRs 0012 and 0014. Removal and
old-generation cleanup remain disabled.

Publish every reviewed package as a complete root-owned generation at its unique
content digest. Never rewrite or delete a published generation. Update the public
command by atomically renaming a newly prepared symlink over the existing managed
symlink. Bind approval to the candidate and the expected current generation;
reject stale decisions, unknown links and incompatible artifacts.

Check for running managed tools and defer when observed, but treat this as a
best-effort scheduling preference. A launch racing publication may run either
complete generation. Safety comes from retaining both, not from process scans,
file permissions used as execution locks, or a kernel/system extension. Do not
kill a tool to make an update proceed.

Persist a protected generation receipt alongside the executable before
publication. It binds version, digest, size and receipt format to the independently
verified artifact. Published generations and their receipts are immutable.
Recognize the exact stage-two generation without a receipt for compatibility;
do not infer trust for other unreceipted directories. Retained verified generations
remain eligible Targets subject to the same live identity and credential policy
checks. Neither activation nor retention grants credential access.

The initial candidate remains the artifact in the signed app's sealed catalog.
Discovery compares it with the active protected receipt without asking for
approval. It is not an upstream-release feed or permission to execute arbitrary
GitHub release downloads. Automatic updates apply only to unambiguously newer
minor/patch stable versions when enabled; major and unclassified transitions
require explicit action. Recheck current settings before requesting publication.

Failure before command-link publication preserves the active generation. A
complete candidate may remain unused and be validated on retry. Do not delete a
published candidate on rollback, since direct execution may already have begun.
Old code remains directly executable: this is compatibility retention, not
revocation. A future revocation or garbage-collection feature needs its own design.
