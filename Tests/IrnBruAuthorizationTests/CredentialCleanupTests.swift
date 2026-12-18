import Foundation
import SQLite3
import Security
import Testing
@testable import IrnBruAuthorization

@Test func gcloudCleanupPreservesUnrelatedRowsAndRejectsStaleCredentials() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let legacy = root.appendingPathComponent("legacy_credentials/user@example.com")
    try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    func query(_ file: String, _ sql: String) throws -> [String] {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        try #require(sqlite3_open(root.appendingPathComponent(file).path, &db) == SQLITE_OK)
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        try #require(sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK)
        var rows: [String] = []
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_DONE: return rows
            case SQLITE_ROW: rows.append(String(cString: sqlite3_column_text(stmt, 0)))
            default: throw AuthorizationFailure("SQLite fixture failed.")
            }
        }
    }

    let credential = #"{"refresh_token":"fixture"}"#
    let index = root.appendingPathComponent("irnbru_accounts.json")
    try Data(#"["other"]"#.utf8).write(to: index)
    let adc = legacy.appendingPathComponent("adc.json")
    try Data(credential.utf8).write(to: adc)
    _ = try query("credentials.db", "CREATE TABLE credentials(account_id TEXT PRIMARY KEY, value BLOB)")
    _ = try query("credentials.db", "INSERT INTO credentials VALUES ('service','{\"type\":\"service_account\"}'), ('user@example.com', '\(credential)')")
    _ = try query("access_tokens.db", "CREATE TABLE access_tokens(account_id TEXT PRIMARY KEY, access_token TEXT)")
    _ = try query("access_tokens.db", "INSERT INTO access_tokens VALUES ('service','temporary'), ('user@example.com','temporary')")
    func scan() -> [CredentialCleanup] {
        CredentialCleanup.scan(tools: [.gcloud], home: root.path, environment: ["CLOUDSDK_CONFIG": root.path])
    }
    let targets = scan()
    #expect(targets.count == 3)
    let stale = try #require(targets.first { $0.location.hasSuffix("/credentials.db") })
    _ = try query("credentials.db", "UPDATE credentials SET value = '{\"refresh_token\":\"new\"}' WHERE account_id = 'user@example.com'")
    #expect(throws: AuthorizationFailure.self) { try stale.delete() }
    #expect(try query("credentials.db", "SELECT count(*) FROM credentials") == ["2"])
    for target in scan() { try target.delete() }
    #expect(scan().isEmpty)
    #expect(try query("credentials.db", "SELECT account_id FROM credentials") == ["service"])
    #expect(try query("access_tokens.db", "SELECT count(*) FROM access_tokens") == ["0"])
    #expect(try String(contentsOf: index, encoding: .utf8) == #"["other"]"#)
}

@Test func cleanupRemovesOnlyReviewedCredentialFields() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    func fixture(_ path: String, _ contents: String) throws {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
    }

    try fixture(".azure/msal_token_cache.json", #"{"AccessToken":{"one":{"secret":"example"}}}"#)
    try fixture(".aws/credentials", "[work]\naws_access_key_id = id\naws_secret_access_key = example\n[other]\naws_access_key_id = keep\n")
    try fixture(".config/cloudflare/config/work.json", #"{"oauth_token":"example"}"#)
    try fixture(".config/doctl/config.yaml", "auth-contexts:\n  work: example\n")
    try fixture(".config/configstore/firebase-tools.json", #"{"tokens":{"refresh_token":"example"}}"#)
    try fixture(".fly/config.yml", "access_token: example\n")
    try fixture(".config/gcloud/application_default_credentials.json", #"{"refresh_token":"example"}"#)
    try fixture(".railway/config.json", #"{"user":{"accessToken":"@av"},"token":"project metadata"}"#)
    try fixture(".railway/config-dev.json", #"{"user":{"accessToken":"example"}}"#)
    try fixture(".supabase/access-token", "example")
    try fixture("custom-supabase/access-token", "second")
    try fixture(".vercel/auth.json", #"{"token":"example"}"#)
    try fixture(".local/share/python_keyring/keyring_pass.cfg", "[fixture]\naccount = ZXhhbXBsZQ==\n")
    let github = """
    github.com:
        user: alice
        users:
            alice:
                refreshable_oauth_token:
                    access_token: example
                    refresh_token: example
                    expires_in: 28800
                access_token: unrelated
        oauth_token: example

    """
    try fixture(".config/gh/hosts.yml", github)
    try fixture(".aws/config", "[default]\nregion = eu-west-1\naws_secret_access_key = old\n")
    let keychain = try temporaryKeychain(home)
    defer { SecKeychainDelete(keychain) }
    func scan() -> [CredentialCleanup] {
        CredentialCleanup.scan(tools: Set(CredentialTool.allCases), home: home.path, environment: [:], keychain: keychain)
    }
    func supabase(_ directory: String) -> [CredentialCleanup] {
        CredentialCleanup.scan(tools: [.supabase], home: home.path,
                               environment: ["SUPABASE_HOME": directory], keychain: keychain)
    }
    #expect(supabase("").count == 1)
    #expect(supabase(home.path + "/.supabase/").count == 1)
    let custom = supabase(home.path + "/custom-supabase")
    #expect(custom.count == 2)
    try #require(custom.first { $0.location == "~/custom-supabase/access-token" }).delete()
    #expect(!FileManager.default.fileExists(atPath: home.path + "/custom-supabase/access-token"))
    #expect(FileManager.default.fileExists(atPath: home.path + "/.supabase/access-token"))
    let findings = scan()
    #expect(Set(findings.map(\.tool)) == Set(CredentialTool.allCases.filter { $0.packageName != nil }))
    #expect(findings.filter { $0.tool == .railway }.map(\.location) == ["~/.railway/config-dev.json"])
    #expect(findings.allSatisfy { !$0.location.contains("ZXhhbXBsZQ==") })
    let stale = try #require(findings.first { $0.location == "~/.aws/config" })
    try fixture(".aws/config", "[default]\nregion = eu-west-1\naws_secret_access_key = changed\n")
    #expect(throws: AuthorizationFailure.self) { try stale.delete() }
    for target in scan() { try target.delete() }
    #expect(scan().isEmpty)
    func contents(_ path: String) throws -> String {
        try String(contentsOf: home.appendingPathComponent(path), encoding: .utf8)
    }
    #expect(try contents(".aws/credentials") == "[work]\n[other]\naws_access_key_id = keep\n")
    #expect(try contents(".aws/config") == "[default]\nregion = eu-west-1\n")
    #expect(try contents(".config/gh/hosts.yml") == github.components(separatedBy: "\n").filter { !$0.hasSuffix(": example") }.joined(separator: "\n"))
    #expect(try contents(".railway/config.json").contains("project metadata"))
    #expect(!FileManager.default.fileExists(atPath: home.path + "/.supabase/access-token"))
}

private func temporaryKeychain(_ directory: URL) throws -> SecKeychain {
    let path = directory.appendingPathComponent("fixture.keychain").path
    var temporary: SecKeychain?
    let password = Array("fixture".utf8)
    try #require(password.withUnsafeBytes {
        SecKeychainCreate(path, UInt32($0.count), $0.baseAddress, false, nil, &temporary)
    } == errSecSuccess)
    return try #require(temporary)
}

@Test func cleanupDeletesOnlyExposedKeychainItems() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let keychain = try temporaryKeychain(directory)
    defer { SecKeychainDelete(keychain) }
    var security: SecTrustedApplication?
    try #require(SecTrustedApplicationCreateFromPath("/usr/bin/security", &security) == errSecSuccess)
    let application = try #require(security)
    for (account, trustedApps) in [("public", [application]), ("private", [])] {
        var access: SecAccess?
        try #require(SecAccessCreate("fixture" as CFString, trustedApps as CFArray, &access) == errSecSuccess)
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "gh:github.com",
            kSecAttrAccount as String: account, kSecAttrAccess as String: try #require(access),
            kSecUseKeychain as String: keychain, kSecValueData as String: Data("example".utf8)
        ]
        try #require(SecItemAdd(item as CFDictionary, nil) == errSecSuccess)
    }
    let items = CredentialCleanup.scan(tools: [.gh], home: directory.path, environment: [:], keychain: keychain)
    #expect(items.count == 1)
    try #require(items.first).delete()
    for (account, expected) in [("private", errSecSuccess), ("public", errSecItemNotFound)] {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "gh:github.com",
                                    kSecAttrAccount as String: account, kSecMatchSearchList as String: [keychain],
                                    kSecReturnAttributes as String: true]
        #expect(SecItemCopyMatching(query as CFDictionary, nil) == expected)
    }
}

@Test func cleanupRefusesReplacedFilesAndSymlinks() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent(".fly/config.yml")
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    let body = Data("access_token: fixture\n".utf8)
    try body.write(to: file)
    let target = try #require(CredentialCleanup.scan(tools: [.fly], home: root.path, environment: [:]).first)
    let other = root.appendingPathComponent("other")
    try FileManager.default.moveItem(at: file, to: other)
    try FileManager.default.createSymbolicLink(at: file, withDestinationURL: other)
    #expect(throws: AuthorizationFailure.self) { try target.delete() }
    #expect(CredentialCleanup.scan(tools: [.fly], home: root.path, environment: [:]).isEmpty)
    #expect(try Data(contentsOf: other) == body)
}

@Test func doctlCleanupIncludesExplicitConfigAlongsideDefaultAndRejectsStaleEdits() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let standard = home.appendingPathComponent(".config/doctl/config.yaml")
    try FileManager.default.createDirectory(at: standard.deletingLastPathComponent(), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    let custom = home.appendingPathComponent("work.yaml")
    let body = "access-token: synthetic\nauth-contexts:\n  work: fixture\noutput: json\n"
    for url in [standard, custom] { try Data(body.utf8).write(to: url) }
    func scan(_ path: String) -> [CredentialCleanup] {
        CredentialCleanup.scan(tools: [.doctl], home: home.path, environment: ["DIGITALOCEAN_CONFIG": path])
    }
    #expect(scan(standard.path).count == 1)
    #expect(scan("work.yaml").count == 1)
    let items = scan(custom.path)
    #expect(items.count == 2)
    let stale = try #require(items.first { $0.location == "~/work.yaml" })
    try Data((body + "# changed\n").utf8).write(to: custom)
    #expect(throws: AuthorizationFailure.self) { try stale.delete() }
    let current = try #require(scan(custom.path).first { $0.location == "~/work.yaml" })
    try current.delete()
    #expect(try String(contentsOf: custom, encoding: .utf8) == "auth-contexts:\noutput: json\n# changed\n")
    #expect(try String(contentsOf: standard, encoding: .utf8) == body)
}
