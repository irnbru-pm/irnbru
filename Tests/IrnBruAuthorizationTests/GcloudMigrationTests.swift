import Foundation
import SQLite3
import Testing
@testable import IrnBruAuthorization

@Test func gcloudMigrationMovesSupportedAccountsAndCanRetry() throws {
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

    let account = "user@example.com"
    let credential = #"{"type":"authorized_user","client_id":"32555940559.apps.googleusercontent.com","client_secret":"ZmssLNjJy2998hD4CTg2ejr2","refresh_token":"fixture","token_uri":"https://oauth2.googleapis.com/token","revoke_uri":"https://oauth2.googleapis.com/revoke"}"#
    let index = root.appendingPathComponent("irnbru_accounts.json")
    try Data(#"["other"]"#.utf8).write(to: index)
    let adc = legacy.appendingPathComponent("adc.json")
    try Data(credential.utf8).write(to: adc)
    _ = try query("credentials.db", "CREATE TABLE credentials(account_id TEXT PRIMARY KEY, value BLOB)")
    _ = try query("credentials.db", "INSERT INTO credentials VALUES ('service','{\"type\":\"service_account\"}'), ('user@example.com', '\(credential)')")
    _ = try query("access_tokens.db", "CREATE TABLE access_tokens(account_id TEXT PRIMARY KEY, access_token TEXT)")
    _ = try query("access_tokens.db", "INSERT INTO access_tokens VALUES ('service','temporary'), ('user@example.com','temporary')")
    var saved: [String: Data] = [:]
    func migrate(cleanup: Bool = true) throws {
        try HomebrewCredentialMigration.moveGcloud(directory: root, confirmCleanup: { cleanup }) { data, key in
            if let existing = saved[key], existing != data { throw AuthorizationFailure("Conflicting destination") }
            saved[key] = data
        }
    }
    let key = GcloudContext.key(for: account)
    saved[key] = Data("existing".utf8)
    #expect(throws: (any Error).self) { try migrate() }
    #expect(try query("credentials.db", "SELECT account_id FROM credentials ORDER BY 1") == ["service", account])
    #expect(FileManager.default.fileExists(atPath: adc.path))
    #expect(try JSONDecoder().decode([String].self, from: Data(contentsOf: index)) == ["other"])
    saved.removeAll()
    try migrate(cleanup: false)
    #expect(saved[key] != nil)
    #expect(try query("credentials.db", "SELECT account_id FROM credentials ORDER BY 1") == ["service", account])
    #expect(FileManager.default.fileExists(atPath: adc.path))

    // Simulate a failure after custody and index publication, before source cleanup.
    let boto = legacy.appendingPathComponent(".boto")
    try Data("custom configuration".utf8).write(to: boto)
    #expect(throws: (any Error).self) { try migrate() }
    #expect(saved[key] != nil)
    #expect(try query("credentials.db", "SELECT account_id FROM credentials ORDER BY 1") == ["service", account])
    try FileManager.default.removeItem(at: boto)
    try migrate()
    // A second run must not report a successful import of zero user accounts.
    #expect(throws: AuthorizationFailure.self) { try migrate() }
    #expect(saved.count == 1)
    let value = try #require(saved[key])
    try GcloudContext.validateCredential(String(decoding: value, as: UTF8.self))
    #expect(try query("credentials.db", "SELECT account_id FROM credentials") == ["service"])
    #expect(try query("access_tokens.db", "SELECT account_id FROM access_tokens") == ["service"])
    #expect(try JSONDecoder().decode([String].self, from: Data(contentsOf: index)) == ["other", account])
    #expect(!FileManager.default.fileExists(atPath: adc.path))
}

@Test func gcloudMigrationRedactsTokensOnlyWithConsentAndSkipsLinkedFiles() throws {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    let logs = root.appendingPathComponent("logs/2026.12.28")
    try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = logs.appendingPathComponent("login.log")
    let other = root.appendingPathComponent("outside")
    let link = logs.appendingPathComponent("linked.log")
    let input = "☁️ access ya29.abcdefghijklmnopqrst\nrefresh 1//abcdefghijklmnopqrst\nunchanged"
    try input.write(to: file, atomically: true, encoding: .utf8)
    try input.write(to: other, atomically: true, encoding: .utf8)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other)
    #expect(HomebrewCredentialMigration.googleLogAudit(directory: root, redact: false) != nil)
    #expect(try String(contentsOf: file, encoding: .utf8) == input)
    #expect(HomebrewCredentialMigration.googleLogAudit(directory: root, redact: true) != nil)
    #expect(try String(contentsOf: other, encoding: .utf8) == input)
    let result = try String(contentsOf: file, encoding: .utf8)
    #expect(result == "☁️ access " + String(repeating: "*", count: 25) + "\nrefresh " + String(repeating: "*", count: 23) + "\nunchanged")
    try FileManager.default.removeItem(at: link)
    #expect(HomebrewCredentialMigration.googleLogAudit(directory: root, redact: false) == nil)
}

@Test func googleLogRedactsIDTokenOnlyAfterApproval() throws {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    let logs = root.appendingPathComponent("logs")
    try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = logs.appendingPathComponent("sdk.log")
    let token = "eyJhbGciOiJSUzI1NiJ9.eyJleHAiOjF9.synthetic_signature-1"
    let input = "☁️ {\"id_token\":\"\(token)\"} id_token=\(token)&version=1.2.3"
    try input.write(to: file, atomically: true, encoding: .utf8)
    #expect(HomebrewCredentialMigration.googleLogAudit(directory: root, redact: false) != nil)
    #expect(try String(contentsOf: file, encoding: .utf8) == input)
    #expect(HomebrewCredentialMigration.googleLogAudit(directory: root, redact: true) == nil)
    let expected = input.replacingOccurrences(of: token, with: String(repeating: "*", count: token.utf8.count))
    #expect(try String(contentsOf: file, encoding: .utf8) == expected)
}
