import Foundation
import Security
import Testing
@testable import IrnBruAuthorization

@Test func newSecretDefaultsEnableSyncAndAfterFirstUnlock() throws {
    let defaults = KeychainDefaults()
    #expect(defaults.syncEnabled)
    #expect(defaults.accessibleAfterFirstUnlock)
    #expect(try JSONDecoder().decode(KeychainDefaults.self, from: JSONEncoder().encode(defaults)) == defaults)
}

@Test func keychainCreationAttributesSupportEveryPreferenceCombination() {
    for (sync, unlocked, expected) in [
        (true, true, kSecAttrAccessibleAfterFirstUnlock),
        (true, false, kSecAttrAccessibleWhenUnlocked),
        (false, true, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly),
        (false, false, kSecAttrAccessibleWhenUnlockedThisDeviceOnly)
    ] {
        let attributes = KeychainDefaults(syncEnabled: sync, accessibleAfterFirstUnlock: unlocked).creationAttributes
        #expect(attributes[kSecAttrSynchronizable as String] as? Bool == sync)
        #expect(attributes[kSecAttrAccessible as String] as? String == expected as String)
    }
}

@Test func replacingSecretValuesPreservesExistingKeychainAttributes() {
    let data = Data("replacement".utf8)
    let update = VaultStore.valueUpdate(data)
    #expect(Set(update.keys) == [kSecValueData as String])
    #expect(update[kSecValueData as String] as? Data == data)
}
