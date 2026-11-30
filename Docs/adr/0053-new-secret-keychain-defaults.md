# 0053: Keychain defaults for newly created secrets

General settings expose iCloud Keychain synchronization and access after the
first unlock (including while subsequently locked). Both default to enabled.
These are creation defaults for every credential service in the helper’s inventory. Policies,
blessings, configuration, and the defaults themselves remain device-local.
Defaults are stored in the helper's protected Keychain group, changed through
the authenticated management connection with machine authentication and revision
checks. Secret-use authorization remains unchanged.

New synced secrets use AfterFirstUnlock or WhenUnlocked. New unsynced secrets
use the corresponding ThisDeviceOnly class. Existing items retain their exact
sync and accessibility attributes, including when their values are replaced.
Reads and enumeration include both sync classes. Writes first find the existing
item and update only its value; they must not create a second item simply because
the creation default changed. Ambiguous synced/local matches fail closed for
reads, writes, and deletion. No existing items are migrated.

Sync eligibility does not guarantee delivery: iCloud Keychain must be available
and enabled on the user's devices. Sync does not transfer authorization policies.

Apple references:
- https://developer.apple.com/documentation/security/ksecattrsynchronizable
- https://developer.apple.com/documentation/security/restricting-keychain-item-accessibility
