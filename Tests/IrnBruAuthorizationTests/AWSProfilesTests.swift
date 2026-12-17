import Foundation
import Testing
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

@Test func githubAccountLabelsPreserveEnterpriseHostsAndDetectAmbiguousSlots() throws {
    let plan = try GitHubAccount.labels("""
    git.example.com:
        user: Mona-Lisa
        users:
            Mona-Lisa: {}
            Mona_Lisa: {}
            Bob: {}
    """)
    #expect(plan["GH_TOKEN_GIT_EXAMPLE_COM_MONA_LISA"] == [.init(host: "git.example.com", login: "Mona-Lisa"), .init(host: "git.example.com", login: "Mona_Lisa")])
    #expect(plan["GH_TOKEN_GIT_EXAMPLE_COM_BOB"] == [.init(host: "git.example.com", login: "Bob")])
}

@Test func githubRefreshableAccountUsesItsOwnSlotAndPreservesAmbiguity() throws {
    let source = "github.com:\n    user: alice\n"
    let key = "GH_TOKEN_REFRESHABLE_GITHUB_COM_ALICE"
    let accounts = try GitHubAccount.labels(source)
    let rows = GitHubAccountRow.inventory(keys: [key], accounts: accounts) { _ in
        Issue.record("A refreshable login has no host token to compare")
        return nil
    }
    #expect(rows.first?.title == "@alice · github.com")
    #expect(rows.first?.credentialKeys == [key])
    let ambiguous = try GitHubAccount.labels(source + "refreshable.github.com:\n    user: alice\n")
    #expect(GitHubAccountRow.inventory(keys: [key], accounts: ambiguous) { _ in nil }.first?.title == key)
}

@Test func githubHostDefaultRequiresOneVerifiedAccountOnTheSameHost() throws {
    let accounts = try GitHubAccount.labels("""
    github.com:
        users:
            mxcl: {}
            other: {}
    github.com.example:
        users:
            mxcl: {}
    """)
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
