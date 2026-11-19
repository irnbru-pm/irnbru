# Versioned Homebrew kegs and active dependency references

Accepted November 18, 2026. Existing-installation migration is out of scope for
this pre-release change.

Store ordinary Homebrew bottles at `/opt/bru/pkg/<name>/<version_revision>` using
the formula's effective version, including its revision suffix. Preserve upstream
path conventions during relocation: prefix paths become `/opt/bru`, `opt` remains
an active-formula link, and explicit Cellar paths become versioned `pkg` paths.
Do not infer a public path's owning package or replace it with a hash alias.
Keg-only formulas expose only `opt`; keep formula-private `libexec` out of the
shared prefix.

Recipe `full-bottle-v7` separates the directory name from the receipt identity.
The receipt hashes source metadata, artifact identity, preparation inputs/results,
and dependency names. It does not recursively incorporate dependency hashes.
The approved resolution and publication plan still bind every selected package's
exact inputs and manifest. Dependency updates need not change an unchanged
consumer's identity. Preserve content verification, protected ownership, confined
preparation, one-use approval and stale-state checks.

Retain old version directories. Refuse different prepared contents at an already
used version, including bottle rebuilds, rather than overwrite possibly running
files. A verified v7 keg can be reused when its receipt differs only in the catalog
metadata digest. Keep the original receipt and bind the current metadata digest
during resolution and approval. Journal the exact receipt selected by sealing.
Activation and uninstall recovery require byte-for-byte receipt matches. Supporting reviewed
same-version replacement requires separate publication work; version equality is
never evidence of artifact equality.

Public links change individually under the existing durable recovery journal.
Recovery completes the approved transition, but running programs can observe a
mix of old and new links. Dependency updates can affect unrelated installed
consumers and running processes. Process inspection remains advisory. Retaining
an executable does not promise its original dependency environment or independent
rollback. Continue checking active dependents before uninstall.

This revises the ordinary-bottle layout and runtime-pinning requirements of ADRs
0028, 0029, 0033, 0036 and 0039. The original installation-integrity requirement
remains: ordinary user processes cannot modify published code. gh, AWS and bru
keep their existing storage and identity checks, including the AWS launcher's
same-generation vendor relationship.

Validation covers versioned publication, upgrade, conflicting same-version
contents, keg-only/private linking, unsafe version components, dependency recovery,
retained consumers following an updated opt link, uninstall, and actual herdr
0.9.5 preparation plus Swift receipt validation/sealing in a temporary store.
No system-prefix installation or migration is part of this validation.
