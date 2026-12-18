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

@Test func awsCustomEndpointsCannotBeLostDuringImportOrIssuance() throws {
    let credentials = "[work]\naws_access_key_id=FIXTURE\naws_secret_access_key=SYNTHETIC\n"
    let role = "[profile deploy]\nrole_arn=role\nsource_profile=work\n"
    let url = "https://storage.example.invalid"
    for (key, settings) in [
        ("endpoint_url", "endpoint_url = \(url)"),
        ("endpoint_url", "ENDPOINT_URL: \(url)"),
        ("services", "services = custom\n[services custom]\ns3 =\n  endpoint_url = \(url)"),
        ("services", "services = missing")
    ] {
        let config = role + "[profile work]\nregion=us-east-1\n" + settings + "\n[profile other]\nregion=us-west-2"
        let error = AWSCredentialError.unsupportedProfile("work uses " + key)
        for text in [config, config.replacingOccurrences(of: "\n", with: "\r\n")] {
            let profiles = try AWSProfiles(config: text, credentials: credentials)
            #expect(throws: error) { try profiles.credential("work") }
            #expect(throws: error) { try profiles.digest("work") }
            let rows = profiles.rows(stored: [])
            for name in ["work", "deploy"] {
                let row = try #require(rows.first { $0.name == name })
                #expect(!row.canStore && row.importDigest == nil && row.status == error.localizedDescription)
                #expect(throws: error) {
                    try AWSProfileChain.parse(text, selectedProfile: name, storedProfiles: ["work"])
                }
            }
            #expect(throws: error) {
                try AWSProfileChain.parse(text, selectedProfile: "work", consoleProfiles: ["work"])
            }
            #expect(try AWSProfileChain.parse(text, selectedProfile: "other").selected.region == "us-west-2")
        }
    }
}

@Test func awsDefaultAndRoleEndpointOverridesAreRejectedIndependently() throws {
    let config = """
    [default]
    endpoint_url = https://default.example.invalid
    [profile work]
    region = us-east-1
    [profile deploy]
    source_profile = work
    role_arn = role
    services = custom
    [services custom]
    sts =
      endpoint_url = https://sts.example.invalid
    """
    #expect(throws: AWSCredentialError.unsupportedProfile("default uses endpoint_url")) {
        try AWSProfileChain.parse(config, selectedProfile: "default")
    }
    #expect(throws: AWSCredentialError.unsupportedProfile("deploy uses services")) {
        try AWSProfileChain.parse(config, selectedProfile: "deploy")
    }
    #expect(try AWSProfileChain.parse(config, selectedProfile: "work").selected.region == "us-east-1")
}

@Test func awsEndpointProfilesCannotFallBackToStoredKeysWithAlternateHeaders() throws {
    for header in ["[profile \"work\"]", "[profile  'work']", "[profile\twork]", "[profile work] # custom"] {
        #expect(throws: AWSCredentialError.unsupportedProfile("work uses endpoint_url")) {
            try AWSProfileChain.parse(header + "\nendpoint_url = https://example.invalid",
                                      selectedProfile: "work", storedProfiles: ["work"])
        }
    }
}
