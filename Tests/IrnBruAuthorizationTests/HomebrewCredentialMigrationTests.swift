import Foundation
import Testing
@testable import IrnBruAuthorization

@Test func onboardingMovesAWSKeysOnlyAfterAllVaultWritesSucceed() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("credentials")
    let source = "[work]\naws_access_key_id=TEST\naws_secret_access_key=value\nregion=us-east-1\n"
    try Data(source.utf8).write(to: file)
    #expect(throws: AuthorizationFailure.self) {
        try HomebrewCredentialMigration.moveAWS(directory: dir.path, confirmCleanup: { true }) { _, _ in throw AuthorizationFailure("Canceled") }
    }
    #expect(try String(contentsOf: file, encoding: .utf8) == source)
    var stored: [String: String] = [:]
    try HomebrewCredentialMigration.moveAWS(directory: dir.path, confirmCleanup: { false }) { value, key in stored[key] = value }
    #expect(!stored.isEmpty)
    #expect(try String(contentsOf: file, encoding: .utf8) == source)
    try HomebrewCredentialMigration.moveAWS(directory: dir.path, confirmCleanup: { true }) { value, key in stored[key] = value }
    let key = try AWSProfiles.key("work")
    let value = try #require(stored[key])
    #expect(try JSONDecoder().decode(AWSCredentials.self, from: Data(value.utf8)).secretAccessKey == "value")
    #expect(try String(contentsOf: file, encoding: .utf8) == "[work]\nregion=us-east-1\n")
}

@Test func onboardingMigratesGitHubActiveAndNamedTokenSlots() throws {
    let input = "github.com:\n    user: alice\n    oauth_token: EXAMPLE\n    users:\n        alice:\n            oauth_token: EXAMPLE\n"
    let plan = try HomebrewCredentialMigration.githubFile(input)
    #expect(plan.tokens == ["GH_TOKEN_GITHUB_COM": "EXAMPLE", "GH_TOKEN_GITHUB_COM_ALICE": "EXAMPLE"])
    #expect(plan.accounts["GH_TOKEN_GITHUB_COM_ALICE"] == [.init(host: "github.com", login: "alice")])
    #expect(plan.accounts["GH_TOKEN_GITHUB_COM"] == [.init(host: "github.com", login: nil)])
    #expect(plan.cleaned == "github.com:\n    user: alice\n    users:\n        alice:\n")
    #expect(throws: AuthorizationFailure.self) {
        try HomebrewCredentialMigration.githubFile("github.com:\n    oauth_token: |\n        EXAMPLE")
    }
}

@Test func onboardingGitHubCleanupChecksBothCopiesAndDeletesOnlyImportedReferences() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    try "github.com:\n    user: alice\n".write(to: file, atomically: true, encoding: .utf8)
    typealias Item = HomebrewCredentialMigration.GitHubItem
    let active = Item(reference: Data([1]), key: "active", value: "fixture")
    let named = Item(reference: Data([2]), key: "named", value: "fixture")
    var items = [active, named]
    var verified = true
    var removed: [Data] = []
    func move(_ approve: () -> Bool) throws -> String? {
        try HomebrewCredentialMigration.moveGitHub(path: file.path, confirmCleanup: approve,
            items: { $0 == "github.com" ? items : [] }, save: { _, _ in },
            verify: { _, _ in verified }, remove: { item in
                removed.append(item.reference)
                items.removeAll { $0.reference == item.reference }
            })
    }
    #expect(try move { false } != nil)
    verified = false
    #expect(try move { true } != nil)
    verified = true
    #expect(try move {
        items[1] = Item(reference: named.reference, key: "named", value: "changed")
        return true
    } != nil)
    #expect(removed.isEmpty)
    items = [active, named]
    #expect(try move { true } == nil)
    #expect(removed == [active.reference, named.reference])
}
