# 0043. Reviewed uninstall removes package files and public links

The user selects packages in the app or requests `bru uninstall`. The installer derives one removal plan from local protected receipts, expected link targets and active dependencies. It refuses removal when an active dependent outside the set still requires the package. It leaves orphaned dependencies for the user to review separately.

The helper obtains approval for the plan. Under the package-store lock the installer rechecks the selected receipts, links and relevant installed state. It journals the authorized transition before unlinking, and recovery finishes that same transition. A foreign link or changed receipt stops the operation. Individual links can change at different times. A running-process check reduces disruption but cannot rule out a concurrent launch.

After removing the public links and recording the inventory change, the installer commits a deletion phase. It removes relocation aliases targeting the selected packages and deletes their directories under `/opt/bru/pkg`, including older versions and receipts. Recovery can finish an interrupted deletion after the receipt has gone. Journals from older releases finish only the link removal that the user approved. Credentials, shared configuration and independently installed dependencies remain available.

[Removal planning and execution](../../Sources/IrnBruInstallation/RemovalStore.swift) · [Installation intent](0033-unified-package-store.md#installation-intent)
