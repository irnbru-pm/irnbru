import Foundation
import Security
import Testing
@testable import IrnBruAuthorization

@Test func secretSummaryUsesSavedAttributesAndExcludesValues() throws {
    let date = Date(timeIntervalSince1970: 123456)
    let summary = try SecretSummary(attributes: [
        kSecAttrAccount as String: "example",
        kSecAttrSynchronizable as String: false,
        kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlocked,
        kSecAttrCreationDate as String: date,
        kSecValueData as String: Data("never-export-this".utf8),
    ])
    #expect(summary.name == "example")
    #expect(summary.syncEnabled == false)
    #expect(summary.availableWhenLocked == "No")
    #expect(summary.created == date)
    let encoded = try JSONEncoder().encode(summary)
    let fields = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    #expect(Set(fields.keys) == ["name", "syncEnabled", "accessibility", "created"])
    #expect(try JSONDecoder().decode(SecretSummary.self, from: encoded).created == date)
}

@Test func secretSummaryHandlesLockPoliciesAndMissingAttributes() throws {
    for policy in [kSecAttrAccessibleAfterFirstUnlock, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly] {
        let summary = try SecretSummary(attributes: [kSecAttrAccount as String: "example", kSecAttrAccessible as String: policy])
        #expect(summary.availableWhenLocked == "After first unlock")
    }
    for policy in [kSecAttrAccessibleWhenUnlocked, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly] {
        let summary = try SecretSummary(attributes: [kSecAttrAccount as String: "example", kSecAttrAccessible as String: policy])
        #expect(summary.availableWhenLocked == "No")
    }
    let unknown = try SecretSummary(attributes: [kSecAttrAccount as String: "example"])
    #expect(unknown.syncEnabled == nil)
    #expect(unknown.availableWhenLocked == "Unknown")
    #expect(throws: (any Error).self) { try SecretSummary(attributes: [:]) }
}

@Test func inventorySeparatesProviderStoresAndUserEntryNames() throws {
    typealias Service = VaultStore.CredentialService
    let tools = CredentialTool.allCases.filter { $0.usesCloudSession || [.cf, .fly, .gcloud].contains($0) }
    #expect(Set(tools.compactMap(\.oauthService)) == Set(Service.allCases).subtracting([.general, .awsSSO, .awsLogin, .keyring]))
    let attributes = [kSecAttrAccount as String: "secret/default"]
    #expect(try SecretSummary(attributes: attributes, namedSecrets: false).name == "secret/default")
    #expect(try SecretSummary(attributes: attributes).name == "default")
    #expect(Service(rawValue: "dev.mxcl.irnbru.gate-policy") == nil)
}
