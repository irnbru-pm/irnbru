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
        try HomebrewCredentialMigration.moveAWS(directory: dir.path) { _, _ in throw AuthorizationFailure("Canceled") }
    }
    #expect(try String(contentsOf: file, encoding: .utf8) == source)
    var stored: [String: String] = [:]
    try HomebrewCredentialMigration.moveAWS(directory: dir.path) { value, key in stored[key] = value }
    let key = try AWSProfiles.key("work")
    let value = try #require(stored[key])
    #expect(try JSONDecoder().decode(AWSCredentials.self, from: Data(value.utf8)).secretAccessKey == "value")
    #expect(try String(contentsOf: file, encoding: .utf8) == "[work]\nregion=us-east-1\n")
}

@Test func onboardingMigratesGitHubActiveAndNamedTokenSlots() throws {
    let input = "github.com:\n    user: alice\n    oauth_token: EXAMPLE\n    users:\n        alice:\n            oauth_token: EXAMPLE\n"
    let plan = try HomebrewCredentialMigration.githubFile(input)
    #expect(plan.tokens == ["GH_TOKEN_GITHUB_COM": "EXAMPLE", "GH_TOKEN_GITHUB_COM_ALICE": "EXAMPLE"])
    #expect(plan.labels["GH_TOKEN_GITHUB_COM_ALICE"] == ["@alice · github.com"])
    #expect(plan.labels["GH_TOKEN_GITHUB_COM"] == ["github.com (host default)"])
    #expect(plan.cleaned == "github.com:\n    user: alice\n    users:\n        alice:\n")
    #expect(throws: AuthorizationFailure.self) {
        try HomebrewCredentialMigration.githubFile("github.com:\n    oauth_token: |\n        EXAMPLE")
    }
}

@Test func onboardingCanFinishToolMigrationWithoutSavedAWSKeys() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try HomebrewCredentialMigration.moveAWS(directory: directory.path) { _, _ in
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
    #expect(plan.labels["GH_TOKEN_GIT_EXAMPLE_COM_MONA_LISA"] == ["@Mona-Lisa · git.example.com", "@Mona_Lisa · git.example.com"])
    #expect(plan.labels["GH_TOKEN_GIT_EXAMPLE_COM_BOB"] == ["@Bob · git.example.com"])
}
