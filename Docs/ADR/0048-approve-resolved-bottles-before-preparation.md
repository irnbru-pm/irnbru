# 0048: Approve resolved bottles before preparation

Accepted 2026-11-15.

For a Homebrew core bottle, the isolated worker resolves and validates the exact
dependency graph, then pauses before downloading bottles, extracting files,
relocating or executing reviewed installation scripts. The helper shows
versions, bottle checksums, lifecycle notices and the protected destination
after resolution. Preparation determines the generated files and public paths.

The daemon binds the resolution, operation, installed inventory, connection and
one-use job to the approval digest. After the helper's normal review and
configured authentication, the daemon consumes that approval and sends a release
message over a private inherited socket to the same worker. The message includes
any selected tap hooks. The worker has no writable approval file and proceeds
with the original resolution. The child closes the inherited parent endpoint.
EOF, cancellation or disconnect fails closed.

Before installation the daemon compares every prepared package's name, version,
bottle URL/checksum/tag, metadata checksum, dependency names and notices against
the approved resolution. The existing manifest, dependency-generation, path,
content verification and running-tool checks remain. Inventory changes during
review or preparation require a new review. The installation approval binds the
exact final manifest and public-link state after the worker completes preparation.

Approval covers the exact source artifacts and permitted preparation. The worker remains
isolated, and generated public paths remain subject to the existing allowlist and
collision checks. Scripts remain exact-content reviewed exemptions. Uninstall
continues to review its existing protected receipts and concrete public links.

## Tap inputs and installation review

Third-party tap formulae resolve at a pinned tap revision. The first review
covers the formula source, declared inputs, private build tools and any offered
post-install hook. When preparation discovers an input or redirect destination
outside that approval, the worker pauses for review. Ruby and build subprocesses
stay offline. Downloads go through the worker’s broker.

Before installing a changed tap formula, IrnBru requires a final review of
the staged commands and their destinations. The installer binds that approval
to the prepared plan, job and connection, then rechecks installed state before
installing. For a batch, the helper can complete that review under the initial
approval when the prepared commands match the paths shown to the user.
[Tap compatibility](../Packages/package-compatibility.md#third-party-formulae)

## Preflight and operation presentation (2026-11-17)

The helper creates the operation window before contacting the installer.
App-initiated package operations can show preflight, review, authentication,
preparation and errors in that window. Compact approval cards hide after the
user approves and can reappear for a subsequent review. Canceling a pending
review closes the connection. Once installation starts, the interface offers no
rollback. Progress messages are display data and carry no authority.

The privileged installer checks the requested installed upgrade before starting
resolution. After resolution, and again before releasing the worker, it checks
installed members of the entire dependency closure: protected receipts, supported
layout and existing managed links. A missing requested upgrade fails before
resolution. Once the concrete generations are known, the installer checks for
processes using generations it will replace. The GUI asks for confirmation and
the CLI requires `--allow-running`. Approval binds the names to the prepared
job. A process inspection failure fails closed.

A further preflight runs before sealing prepared files. The final locked
running-process, identity, inventory, public-link and content checks remain: a
tool can start or installation state can change after early checks. New path
collisions, downloaded checksums, generated files and relocation results cannot
all be validated before preparation and remain later failure conditions.

Worker progress is bounded, best-effort display data delivered through the
existing authenticated installer connection. It has no role in approval binding.

## Worker deadlines and lost replies (16 December 2026)

Retain separate [monotonic limits](../../Sources/IrnBruInstallation/BottleApproval.swift).
Resolution gets ten minutes to bound catalog work before review. The separate
prepared-package path gets five minutes for its isolated job. Approved bottle
preparation gets twelve hours per stage for downloads and builds. These bounds
limit how long a stalled worker can occupy the preparation account, workspace
and exclusive lock. The installer can first detect expiry at a polling check
after the corresponding deadline. Progress messages do not reset it.

Review time falls between requests. A connected user may leave the worker
waiting for approval, holding the lock. Disconnect releases the pending job.
An additional download review starts a new preparation interval when approved.
The [helper](../../Sources/IrnBruHelper/BottleInstallationClient.swift) waits
thirteen hours per request, leaving an hour beyond a full preparation interval
for other work including verification and publication. This is not a guarantee
that publication finishes within that hour.

The [activation journal](../../Sources/IrnBruInstallation/BottleStore.swift)
commits the decision. A disconnect before the final connection check prevents
activation. A lost reply after commitment cannot cancel recovery. The helper
reports an uncertain outcome and asks the user to refresh Packages before
retrying.

[Tests](../../Tests/IrnBruInstallationTests/BottleInstallationTests.swift)
passed with simulated clock readings for a day-long approval delay, preparation
past ten minutes, exact expiry and disconnect. The recovery fixture replayed
the committed links. These checks do not simulate a live XPC interruption.

### Live installer checks in Tart, 16 December 2026

A fresh Apple Silicon macOS 27.2 guest ran the signed v0.4.0 preparation
worker. A test build from 8dde4cd1 used a separate launchd service with
mutually pinned test binaries. A command-line probe used the helper’s
BottleInstallationClient over XPC. Only the test copies included fault
injection and clock adjustments. The checks exercised the installer, worker,
client messages, inventory and command links. They did not exercise the GUI
or wait twelve or thirteen hours in real time.

| Test | Observed result |
| --- | --- |
| Advance the preparation clock by eleven minutes while installing tree | The worker continued and installed tree 2.3.2. |
| Withhold the worker’s start message after approval, then advance elapsed time to 43,201 seconds | The client reported the twelve-hour preparation timeout. The worker exited, the jobs directory emptied, inventory stayed unchanged and the next request acquired the lock. Repeated with ed, pv and an upgrade of hello. |
| Terminate the client immediately before the final connection check | The installer observed disconnection. The hello 1.0 fixture stayed linked and runnable. Neither ed nor pv appeared during equivalent first-install trials. |
| Exit the installer after syncing the journal and before activation | The journal remained on disk with hello 1.0 still linked. Reconnecting and reading inventory recovered hello 2.12.3, cleared the journal and switched the public command. A second read returned the same version. |
| Exit after activation and before sending the reply | The client warned that changes might already be active and advised refreshing Packages. Two inventory reads and the public command confirmed watch 4.0.8 replaced the 1.0 fixture without a retry. The pv installation also survived. |
| Delay approval eighteen seconds, allow fifteen seconds for the approval reply, and hold that reply for thirty seconds after activation | Approval succeeded after the delay. The client reported an uncertain outcome at its shortened reply deadline. Inventory and xxhsum showed xxhash 0.8.4 before the late reply. Inventory still showed it afterward. |

The first attempt to simulate a stall with a stop signal produced worker
status 9 before the deadline. The blocked-pipe test above exercised the
deadline instead. Final consecutive inventory responses were byte-identical,
with no pending activation journal or preparation jobs. The production
deadlines and signing requirements are unchanged.

## Batch installation approval, 22 December 2026

Ordinary installs of multiple packages and Homebrew migration use the same
batch path. The first panel lists each requested tap formula’s source and
proposed command paths. The helper proposes the existing Homebrew links
when available and otherwise proposes the command named after the formula. The installer still consumes a separate, one-use approval for the exact
prepared plan. The helper supplies it only after comparing the staged files
and public commands to the prediction for the same job. Changed commands,
additional downloads, hooks and running replacements still require review.

Tap redirect probes run before the larger set of optional core size probes.
For swift-sh 2.5.0 the signed worker includes the nine SwiftPM repository
and commit pairs from the archive’s Package.resolved. It offers them only for
the matching formula and archive digest. After download the worker checks
the actual lockfile against the approved inputs as usual.

Before approval, the helper can remove explicitly rejected roots and resolve
the rest together. After approval, the worker can report failed roots while
preparing independent packages. The installer checks the exact dependency
closure against the original resolution and attributes conflicting paths
to their providers. It rebuilds a narrower plan from the same job’s receipts
and checks it again. A missing executable blocks consumers that require it.

A failed seal blocks that generation and its consumers. Before activation
the installer still checks the full approved state and verifies that dropping
roots did not change public targets or command selections. It journals only
the surviving packages. The helper reports individual outcomes and continues
with independently approved managed tools. Onboarding uses those results to
limit Homebrew cleanup to confirmed successes and unused dependencies.
Cancellation, changed approval state, invalid evidence, and unattributed
failures stop the operation.

Run `Scripts/check-migration /path/to/bru-prepare` on a development Mac
with Xcode and a signed app bundle. The replay checks for additional download
requests, validates the helper’s consent decision against real receipts, and
publishes the mixed batch into a temporary test store. It does not drive the
GUI, the privileged service, or Homebrew cleanup.
