# 0043. Uninstall removes reviewed public links and retains package contents

The user selects packages in the app or requests `bru uninstall`. The installer derives one removal plan from local protected receipts, expected link targets and active dependencies. It refuses removal when an active dependent outside the set still requires the package. It leaves orphaned dependencies for the user to review separately.

The helper obtains approval for the plan. Under the publisher lock the installer rechecks the selected receipts, links and relevant installed state. It journals the authorized transition before unlinking, and recovery finishes that same transition. A foreign link or changed receipt stops the operation. Individual links can change at different times. A running-process check reduces disruption but cannot rule out a concurrent launch.

Keep the files and receipts because running processes may still need them. Retained executables remain accessible by absolute path. Uninstall preserves credentials and user configuration, leaves services alone and runs no teardown scripts. Reinstall verifies retained contents before reuse. Reclaiming space or revoking a credential requires a separate operation.

[Removal planner and publisher](../../Sources/IrnBruInstallation/RemovalStore.swift) · [Installation intent](0046-package-installation-intent.md)
