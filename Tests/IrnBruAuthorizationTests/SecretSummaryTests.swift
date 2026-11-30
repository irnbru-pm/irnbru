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

@Test func inventoryCoversEveryOAuthStoreAndDisplaysItsProfile() throws {
    typealias Service = VaultStore.CredentialService
    let tools = CredentialTool.allCases.filter { $0.usesCloudSession || [.cf, .fly, .gcloud].contains($0) }
    #expect(Set(tools.compactMap(\.oauthService)) == Set(Service.allCases).subtracting([.general, .awsSSO, .awsLogin]))
    for tool in tools {
        let service = try #require(tool.oauthService)
        let key = tool.usesCloudSession ? try CloudSessionContext(profile: tool == .az ? "AzureCloud" : "default").key(for: tool) : "fixture"
        let summary = try service.summary([kSecAttrAccount as String: key])
        #expect(summary.owner == tool.title)
        if tool.usesCloudSession { #expect(summary.displayName == tool.rawValue + "/" + (tool == .az ? "AzureCloud" : "default")) }
    }
    let named = try Service.general.summary([kSecAttrAccount as String: "secret/GH_TOKEN_EXAMPLE"])
    #expect(named.owner == "Named secret")
    #expect(named.name == "GH_TOKEN_EXAMPLE")
    #expect(Service(rawValue: "dev.mxcl.irnbru.gate-policy") == nil)
}

@Test func defaultProfilesHaveDistinctNamesAcrossCredentialServices() throws {
    typealias Service = VaultStore.CredentialService
    let items: [(Service, String, String)] = [
        (.general, "secret/default", "default"),
        (.general, try AWSProfiles.key("default"), "aws/profile/default"),
        (.awsLogin, "default", "aws/login/default"),
        (.firebase, try CloudSessionContext(profile: "default").key(for: .firebase), "firebase/default"),
        (.doctl, try CloudSessionContext(profile: "default").key(for: .doctl), "doctl/default"),
        (.fly, "FLY_ACCESS_TOKEN", "fly/login"),
        (.fly, "FLY_APP_LOGIN", "fly/app/login"),
    ]
    for (service, key, expected) in items {
        let row = try service.summary([kSecAttrAccount as String: key])
        #expect((row.displayName ?? row.name) == expected)
    }
}
