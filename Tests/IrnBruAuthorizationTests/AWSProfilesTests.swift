import Foundation
import Testing
import Security
@testable import IrnBruAuthorization

@Test func awsProfilesMergeFilesAndBindImportsToExactProfile() throws {
    let profiles = try AWSProfiles(config: """
    [default]
    aws_access_key_id=DEFAULT
    aws_secret_access_key=default-secret
    [profile work]
    aws_access_key_id=CONFIG
    aws_secret_access_key=config-secret
    [profile production]
    role_arn=production-role
    source_profile=work
    [sso-session login]
    sso_start_url=https://example.com
    """, credentials: "[work]\naws_access_key_id=FILE\naws_secret_access_key=file-secret\n")
    #expect(try profiles.credential("work").accessKeyID == "FILE")
    #expect(try profiles.credential("default").accessKeyID == "DEFAULT")
    #expect(try profiles.digest("work") != profiles.digest("default"))
    let storage = try SecretSummary(attributes: [kSecAttrAccount as String: try AWSProfiles.key("work"),
        kSecAttrSynchronizable as String: true, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock])
    let rows = profiles.rows(stored: ["work"], accessKeys: ["work": storage])
    #expect(rows.first { $0.name == "production" }?.storage == storage)
    #expect(rows.first { $0.name == "default" }?.storage == nil)
    #expect(rows.filter { $0.hasStoredCredentials == true }.map(\.name) == ["work"])
    #expect(rows.map(\.name) == ["default", "production", "work"])
    #expect(rows.first { $0.name == "production" }?.status == "Uses protected work")
    #expect(rows.first { $0.name == "production" }?.importDigest == nil)
    #expect(throws: AWSCredentialError.self) { try profiles.credential("production") }
    let changed = try AWSProfiles(config: "", credentials: "[work]\naws_access_key_id=FILE\naws_secret_access_key=changed\n")
    #expect(try changed.digest("work") != profiles.digest("work"))
}

@Test func awsProfileResolutionNeverFallsBackOrConfusesNames() throws {
    let chain = try AWSProfileChain.parse("[profile production]\nrole_arn=role\nsource_profile=work", selectedProfile: "production", storedProfiles: ["work"])
    #expect(chain.profiles.map(\.name) == ["work", "production"])
    #expect(try AWSProfileChain.parse("", selectedProfile: "work", storedProfiles: ["work"]).selected.name == "work")
    #expect(throws: AWSCredentialError.self) { try AWSProfileChain.parse("[default]", selectedProfile: "work") }
    #expect(throws: AWSCredentialError.self) { try AWSProfileChain.parse("[profile a]\nrole_arn=a\nsource_profile=b\n[profile b]\nrole_arn=b\nsource_profile=a", selectedProfile: "a") }
    #expect(throws: AWSCredentialError.self) { try AWSProfileChain.parse("[profile a]\nrole_arn=a\nsource_profile=missing", selectedProfile: "a", storedProfiles: ["default"]) }
    for name in ["default", "work", "Work", "team.prod", "team-prod", "team_prod"] {
        #expect(try AWSProfiles.name(forKey: AWSProfiles.key(name)) == name)
    }
    #expect(try AWSProfiles.key("work") != AWSProfiles.key("Work"))
    #expect(AWSProfiles.name(forKey: "AWS_CREDENTIAL") == nil)
    #expect(throws: AWSCredentialError.self) { try AWSProfiles.key("work\n[default]") }
}

@Test func awsUnsupportedProvidersCannotBeImported() throws {
    for field in ["sso_session", "login_session", "credential_process", "web_identity_token_file"] {
        let profiles = try AWSProfiles(config: "[profile work]\n\(field)=unsupported", credentials: "[work]\naws_access_key_id=KEY\naws_secret_access_key=SECRET")
        #expect(profiles.rows(stored: []).first?.kind == "Unsupported")
        #expect(throws: AWSCredentialError.self) { try profiles.credential("work") }
    }
}

@Test func awsRequestsBindToTheSourceProfilesKey() throws {
    let process = try ProcessExecution.capture(getpid())
    let evidence = ExecutionEvidence(kind: .aws, target: process, targetCodeHash: Data([1]), ancestors: [], launchers: [], arguments: ["sts", "get-caller-identity", "--profile", "production"], workingDirectory: "/")
    let chain = try AWSProfileChain.parse("[profile production]\nrole_arn=role\nsource_profile=work", selectedProfile: "production", storedProfiles: ["work"])
    let request = try CredentialRequest(operation: .use, key: AWSProfiles.key("work"), credentialRevision: UUID(), evidence: evidence, tool: .aws, awsChain: chain)
    #expect(request.context.contains("production"))
    #expect(request.context.contains("work"))
    #expect(throws: AuthorizationFailure.self) {
        try CredentialRequest(operation: .use, key: AWSProfiles.key("default"), credentialRevision: UUID(), evidence: evidence, tool: .aws, awsChain: chain)
    }
}

@Test func awsPartialCredentialFileDoesNotMixKeyPairsAcrossFiles() throws {
    let profiles = try AWSProfiles(config: "[profile work]\naws_access_key_id=CONFIG\naws_secret_access_key=CONFIG_SECRET", credentials: "[work]\naws_access_key_id=FILE")
    #expect(throws: AWSCredentialError.self) { try profiles.credential("work") }
    #expect(profiles.rows(stored: []).first?.importDigest == nil)
}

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

@Test func onboardingCanFinishToolMigrationWithoutSavedAWSKeys() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try HomebrewCredentialMigration.moveAWS(directory: directory.path, confirmCleanup: { Issue.record("No plaintext to delete"); return false }) { _, _ in
        Issue.record("An unconfigured tool has no keys to move.")
    }
}


@Test func githubAccountLabelsPreserveEnterpriseHostsAndDetectAmbiguousSlots() throws {
    let plan = try HomebrewCredentialMigration.githubFile("""
    git.example.com:
        user: Mona-Lisa
        users:
            Mona-Lisa: {}
            Mona_Lisa: {}
            Bob: {}
    """)
    #expect(plan.accounts["GH_TOKEN_GIT_EXAMPLE_COM_MONA_LISA"] == [.init(host: "git.example.com", login: "Mona-Lisa"), .init(host: "git.example.com", login: "Mona_Lisa")])
    #expect(plan.accounts["GH_TOKEN_GIT_EXAMPLE_COM_BOB"] == [.init(host: "git.example.com", login: "Bob")])
}

@Test func githubHostDefaultRequiresOneVerifiedAccountOnTheSameHost() throws {
    let accounts = try HomebrewCredentialMigration.githubFile("""
    github.com:
        users:
            mxcl: {}
            other: {}
    github.com.example:
        users:
            mxcl: {}
    """).accounts
    let host = "GH_TOKEN_GITHUB_COM", login = host + "_MXCL", other = host + "_OTHER"
    let enterprise = host + "_EXAMPLE_MXCL"
    let keys = [host, login, other, enterprise]
    var tokens = [host: "shared", login: "shared", other: "different", enterprise: "shared"]
    func rows() -> [GitHubAccountRow] {
        GitHubAccountRow.inventory(keys: keys, accounts: accounts) { tokens[$0] }
    }
    let merged = rows()
    #expect(merged.map(\.key) == [login, other, enterprise])
    #expect(merged.first?.credentialKeys == [login, host])
    #expect(merged.first?.title == "@mxcl")
    #expect(merged.first?.defaultHost == "github.com")
    #expect(merged.last?.defaultHost == nil)
    tokens[other] = "shared"
    #expect(rows().map(\.key) == keys)
    tokens[host] = "rotated"
    #expect(rows().map(\.key) == keys)
    tokens[login] = "rotated"
    tokens[other] = nil
    #expect(rows().map(\.key) == keys)
}

@Test func gitHubMigrationReadsEachKeychainAccountSeparately() throws {
    let host = "migration-" + UUID().uuidString.lowercased()
    let service: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "gh:" + host
    ]
    defer { SecItemDelete(service as CFDictionary) }
    var imported: [String: String] = [:]
    try HomebrewCredentialMigration.copyGitHubService(host) { imported[$1] = $0 }
    #expect(imported.isEmpty)
    for (account, value) in [("", "example-active"), ("alice", "go-keyring-base64:ZXhhbXBsZQ==")] {
        var item = service
        item[kSecAttrAccount as String] = account
        item[kSecValueData as String] = Data(value.utf8)
        try #require(SecItemAdd(item as CFDictionary, nil) == errSecSuccess)
    }
    try HomebrewCredentialMigration.copyGitHubService(host) { imported[$1] = $0 }
    let key = "GH_TOKEN_" + host.uppercased().replacingOccurrences(of: "-", with: "_")
    #expect(imported == [key: "example-active", key + "_ALICE": "example"])
}
