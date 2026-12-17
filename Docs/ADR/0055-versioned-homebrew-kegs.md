# Versioned Homebrew kegs and active dependency references

Accepted November 18, 2026.

Store ordinary Homebrew bottles at `/opt/bru/pkg/<name>/<version_revision>` using
the formula's effective version, including its revision suffix. Preserve upstream
path conventions during relocation: prefix paths become `/opt/bru`, `opt` remains
an active-formula link, and explicit Cellar paths become versioned `pkg` paths.
Core bottle relocation preserves public paths without inferring ownership or
introducing hash aliases for them. Tap bottles may use an immutable alias for
an explicit keg reference when the full path does not fit. Keg-only formulae
normally expose only `opt`. Keep formula-private `libexec` inside the keg.
[Reviewed export exceptions](../Packages/package-compatibility.md#files-and-supplied-defaults)

Recipe `full-bottle-v7` separates the directory name from the receipt identity.
The receipt hashes source metadata, artifact identity, preparation inputs/results,
and dependency names. It does not recursively incorporate dependency hashes.
The approved resolution and installation plan still bind every selected package's
exact inputs and manifest. Dependency updates need not change an unchanged
consumer's identity. Preserve content verification, protected ownership, confined
preparation, one-use approval and stale-state checks.

Retain old version directories until [reviewed cleanup](0058-inactive-generation-cleanup.md).
For Homebrew kegs, refuse different prepared
contents at an already used version, including bottle rebuilds, to protect
files a process might still be using. A verified v7 keg can be reused when its
receipt differs only in the catalog metadata digest. Keep the original receipt
and bind the current metadata digest during resolution and approval. Journal the
exact receipt selected by sealing. For sandboxed tap formulae, a repository
commit, catalog digest or validated download disclosure can change while the
formula source, download evidence, sandbox mode and prepared files remain
identical. Reuse the verified original receipt in that case too. Activation and uninstall recovery require
byte-for-byte receipt matches. Supporting reviewed same-version replacement for
Homebrew requires changes to the installer. Check artifact identity independently
of version equality.

Public links change individually under the existing durable recovery journal.
Recovery completes the approved transition, but running programs can observe a
mix of old and new links. Dependency updates can affect unrelated installed
consumers and running processes. Process inspection remains advisory. Retaining
an executable does not promise its original dependency environment or independent
rollback. Continue checking active dependents before uninstall.

Ordinary user processes cannot modify installed code. Managed packages,
including gh, AWS and gcloud, also use versioned install directories. Managed
and ecosystem packages can install different contents under the same version
using a separate revision such as `1.100.1_2`. Their receipts still bind
the installed contents, and the AWS launcher and vendor executable stay in the
same generation. The bundled `bru` command is installed directly at
`/opt/bru/bin/bru`.

## Supplied configuration and variable data

Relocate configuration references to `/etc`. Never install files there.
Publish the supplied templates under `/opt/bru/etc` across keg versions. On upgrade, replace an untouched default.
Preserve a locally edited file and write its incoming default alongside it
with a `.default` suffix.

Keep supplied variable-data examples under `var.example` in the protected keg.
Ordinary runtime variable-data references use `/var`, where installation leaves
runtime directory creation to the tool or its operator.
[Configuration paths and exceptions](../Packages/package-compatibility.md#files-and-supplied-defaults)

## Validation

Validation covers versioned installation, upgrade, conflicting same-version
contents, keg-only/private linking, unsafe version components, dependency recovery,
retained consumers following an updated opt link, uninstall, and actual herdr
0.9.5 preparation plus Swift receipt validation/sealing in a temporary store.

### Dependencies started after approval

[Issue #28](https://github.com/irnbru-pm/irnbru/issues/28) keeps the running
process check scoped to replacements. Reusing an unchanged generation leaves
its executable in place. Recheck replacements at publication because a process
can start after review. Defer any replacement whose running status the user
has not approved, before committing the activation journal.

On macOS, `dependencyStartedAfterApproval` launched a copy of `/bin/sleep`
from an installed fixture after consuming approval for a new client. With the
same dependency generation the client installed while the process continued.
With a new generation the installer left the original command in place,
published no client and wrote no journal. After the process exited, a fresh
review and publication succeeded.

### Inventory changes during preparation

For [#29](https://github.com/irnbru-pm/irnbru/issues/29), keep the installed
package inventory and dependency graph bound to resolution and approval.
The worker can use installed packages to resolve dependencies and the
installer checks conflicts across packages. Preserve explicit intent for
all command families because it can select a different public command.
Other promotions only change listing and removal intent. Exclude those
flags from approval snapshots and merge current intent under the lock at
publication. The public inventory still reports every explicit package.

In a disposable store, promoting an unrelated dependency during preparation
preserved approval and both explicit roots. A conflicting destination,
modified staged bytes and modified protected bytes in a reused dependency
each stopped activation before the journal or new opt link appeared.
An ImageMagick selection change altered the approval snapshot. This checks
the affected generations. It does not scan unrelated executables for damage.

### Reused dependency size

For [#26](https://github.com/irnbru-pm/irnbru/issues/26), there is no longer a
4 GiB aggregate publication limit. Keep existing files out of newly staged
bytes. The installer still validates their receipts and streams the files
through SHA-256 in 1 MiB chunks. Verification costs reads and CPU.

The 64 GiB individual file limit bounds file creation and verification and
is checked on receipt decoding. The Homebrew worker also checks file sizes
during extraction and bounds archive expansion at 128 GiB to limit disk
usage. Compressed download sizes alone cannot establish expanded size.

With `IRNBRU_TEST_LARGE_STORE=1`, the macOS installer test published a
4 GiB + 1 byte fixture, removed its staging directory and installed a
five-byte client referencing it. The dependency retained its inode and
size. This exercises sealing, publication and recovery, without a download.

### Activation journal budget

For [#27](https://github.com/irnbru-pm/irnbru/issues/27), retain the 1 GiB
journal file limit to bound disk use and the amount recovery must read.
This is not a peak memory bound. The 256 MiB new-manifest limit bounds one
incoming plan. Previous receipts can come from many separate transactions.

After sealing determines which roots succeeded and which exact receipts
will be reused, reject a base64 payload that alone exceeds 1 GiB before
allocating its encoded form. Check the complete JSON including the actual
links and generated indexes before writing the temporary journal. Recovery
uses the same file limit. An oversized batch can be retried in smaller groups.

With `IRNBRU_TEST_LARGE_STORE=1`, six installed receipts padded to 128 MiB
each with legal JSON whitespace and small replacements exceeded the budget.
No activation journal appeared and every original link survived. Retrying
three at once replayed successfully with 384 MiB of previous receipts.
Separate interruption tests exercise partial link publication, retirement
and refusal to overwrite an unexpected target.
