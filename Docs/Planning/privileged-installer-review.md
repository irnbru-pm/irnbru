# Privileged installer review

Reviewed revision `cc89a12e` for [#89](https://github.com/irnbru-pm/irnbru/issues/89) on December 30, 2026.

[ADR 0010](../ADR/0010-helper-owned-engine-and-mac-approvals.md) assigns credentials, user approval and policy decisions to the per-user helper. The installer trusts that signed helper to obtain approval. It independently checks the proposed filesystem change. A connection proves caller identity, not that a person clicked a button.

## Caller and operation inventory

[InstallationIPC.swift](../../Sources/IrnBruCore/InstallationIPC.swift) defines two disjoint interfaces. Both listeners reject UID 0 and require Apple-anchored signatures for team ZU76A67LGU, the specific client identifier and absence of the get-task-allow entitlement. The installer runs as root. Clients check the installer identity.

### Package listener

Only `dev.mxcl.irnbru.helper` can call [these methods](../../Sources/IrnBruInstaller/main.swift). The store opens a protected prefix under `/opt/bru`. Even inventory can initialize the store, take locks and reconcile interrupted work. Pure display and JSON encoding need no privileges themselves. Keeping store reads here gives the helper a consistent view of protected receipts and pending changes.

| Operation | Additional checks | Effects and privilege needed |
| --- | --- | --- |
| `bottleInventory` | Store validation and inventory checks | Read installed generations and explicit selections. A fresh inventory can create the lock, opt directory and explicit list. |
| `status`, `installationState` | Check managed GitHub CLI state | Report gh status or candidate and installed receipt. No requested publication. |
| `gcloudInstallationState`, `cfInstallationState`, `azInstallationState`, `doctlInstallationState`, `vercelInstallationState`, `firebaseInstallationState`, `hogInstallationState`, `supabaseInstallationState`, `keyringInstallationState`, `railwayInstallationState`, `flyInstallationState`, `awsInstallationState` | Fixed tool per selector, managed link and receipt checks | Read the corresponding protected installation. No caller-supplied path or requested publication. |
| `prepareBottle`, `prepareBottleUpgrade`, `prepareBatch` | Bound catalog size, validate requested names or a typed package, check job exclusivity and compare inventory | Manage the isolated account, private workspace and worker lifetime. Already installed requests can mark packages explicit. Return a connection-bound review before activating new content. |
| `keepPackageListed` | Connected caller and installed bottle | Promote an installed package in the protected explicit list. |
| `prepareUninstall`, `prepareCleanup` | Bound names, exclusive job, store-selected plan | Inspect protected links and generations. Hold the review for this connection. No requested unlink or deletion yet. |
| `approveBottleStep` | Consume the matching job and digest on the live connection, restrict hooks to those offered, revalidate the plan and affected state | Continue preparation or return another review. Commit reviewed generations, receipts and links, uninstall managed links or clean up selected detached generations under lock. |
| `publishBundle` | Known Isotope, bounded review, pinned or validated release, archive digest, identity and replacement checks | Install gh or a signed bundle into a protected generation and switch its managed link. The helper supplies the running-tool override where supported. |
| `publishAWS` | Fixed digest, matching previous installation, package hash, pinned tree and launcher | Stage the AWS payload and publish the managed version, receipt and launcher. |
| `refreshBundledCLI` | Fixed bundled sources and managed destinations as below | Refresh the shared CLI, shell path and eligible AWS launcher. |

`installationProgress` is a callback from the installer to the helper. It carries display text and gives the helper no additional root operation.

### Lifecycle and maintenance listeners

Only `dev.mxcl.irnbru` can call [these methods](../../Sources/IrnBruInstaller/InstallerLifecycle.swift). The maintenance process starts with `--retire-installer`, has no installer instance and never starts a package listener. Unknown launch arguments fail closed.

| Operation | Scope and effects |
| --- | --- |
| `generation` | Return the launch environment generation or an empty string. No write or independent privilege needed. |
| `refreshCLI` | Normal daemon only. Require the current nonempty generation. Copy the verified bundled bru to `/opt/bru/bin/bru`, protect unrelated commands and check component versions. Ensure `/etc/paths.d/bru` and refresh only an eligible managed AWS launcher from pinned resources. No package selection. |
| `trashHomebrew` | Normal daemon only. Use the connection UID and its account home. Check protected /opt, source inode and ownership, caller-owned regular bin/brew and caller-owned Trash through directory descriptors. Exclusively rename /opt/homebrew into that Trash. No overwrite or recursive deletion fallback. |
| `waitForIdle` | The normal daemon drains work and takes the package locks. Only maintenance can retire services, under lock, using launchctl against the fixed predecessor and current system labels. Each listener rejects the other mode. |
| `releaseIdle` | Release this connection’s wait. Disconnect also ends the lease. No arbitrary service, path or command argument. |

A disconnect discards pending reviews. After a durable commitment, [activation](../../Sources/IrnBruInstallation/BottleStore.swift), [uninstall](../../Sources/IrnBruInstallation/RemovalStore.swift) and [cleanup](../../Sources/IrnBruInstallation/GenerationCleanup.swift) recover from their protected records. Activation checks recorded links against the plan and allowed prior targets. Removal rechecks targets and cleanup finishes the detached generation. Unexpected replacements must survive.

## Who handles package content

- The [worker launcher](../../Sources/CProcessInfo/PackageWorker.c) clears supplementary groups and drops to `_irnbru_prepare`. [bru-prepare](../../Native/bru/src/preparation_sandbox.rs) verifies its identity and confines work before processing package input. Package resolution, bottle downloads, unpacking and permitted preparation scripts run there. Root validates worker plans, manifests and staged files before protected publication.
- The [user helper](../../Sources/IrnBruHelper/ToolDownload.swift) downloads Isotopes. Root rechecks the candidate and bytes. GitHub CLI uses a signed executable. Two extraction exceptions remain. [Signed bundles](../../Sources/IrnBruInstallation/SignedCLIPackage.swift) use system tar after digest validation in a private stage with ownership restoration, ACLs, xattrs and Mac metadata disabled. The installer checks bundle layout, permissions, signature and version. AWS uses system pkgutil --expand-full on a pinned package in private staging, then checks the payload against a bundled manifest. Vendor installer scripts do not run.
- Neither extractor intrinsically needs root. Both currently produce private trees directly for verification. Moving extraction safely requires a worker handoff that prevents mutation between verification and activation, preserves signed bundle contents and rechecks the protected copy. This remains a hardening opportunity. The system parsers still run privileged on authenticated bytes.

## Verification

Removed the disabled jq state, jq install and gh removal selectors and the redundant gh install and update selectors. GitHub CLI uses the reviewed publication path. Removed the obsolete removal forwarding and string dispatcher. No further release blocker identified within this review.

- Signed local build passed. 197 targeted Swift tests passed across five test runs, including the lifecycle selector allowlist, unrelated CLI and Homebrew targets, interrupted activation, uninstall and cleanup. Filter used was `IrnBruInstallationTests|Installer|HomebrewTrash|[Rr]ecovery|[Bb]undledCLI`.
- Ran `Tests/Integration/test-installer-ipc.sh --tart bru-89` in a disposable macOS 27.2 guest with Homebrew. Loaded both signed services via launchctl using copies of their plists with absolute Program paths. This exercised real XPC with temporary signed test clients, outside the onboarding and service registration UI.
- Valid inventory and generation worked. A valid refresh installed a byte-identical root-owned mode 0555 bru and correct shell path. Ad hoc clients, the wrong client for each interface and a debuggable helper on the package listener were rejected. Stale generation, stale Homebrew inode, both wrong retirement modes, missing job, unoffered hook and invalid bundle and AWS requests failed.
- After initialization and valid refresh, snapshots matched across the denial tests. Compared paths, inodes, modes, owners, groups, sizes and regular file hashes under /opt/bru and /etc/paths.d, plus Homebrew directory and brew executable metadata and the executable hash. The guest was deleted. Recovery used fixture tests. No live AWS account, destructive Homebrew move or real service retirement was exercised in this guest.
