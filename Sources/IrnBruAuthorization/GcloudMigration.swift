import Foundation
import SQLite3

extension HomebrewCredentialMigration {
    package static func moveGcloud(confirmCleanup: () -> Bool) throws -> String? {
        try moveGcloud(directory: URL(fileURLWithPath: NSHomeDirectory() + "/.config/gcloud"),
                       confirmCleanup: confirmCleanup, save: VaultStore.CredentialService.gcloud.store.insertGoogleCredential)
    }

    @discardableResult
    static func moveGcloud(directory: URL, confirmCleanup: () -> Bool, save: (Data, String) throws -> Void) throws -> String? {
        guard FileManager.default.fileExists(atPath: directory.appendingPathComponent("credentials.db").path) else { throw AuthorizationFailure("No Google Cloud login database. Sign in again.") }
        let directory = try resolvedPath(directory)
        let source = directory.appendingPathComponent("credentials.db")
        // Match the Python adapter's account-index lock. Keep SQLite's writer lock until
        // Keychain and the index are durable, so a retry can finish a partial move.
        let lock = open(directory.appendingPathComponent("irnbru_accounts.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw AuthorizationFailure("Cannot open Google Cloud account index lock.") }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw AuthorizationFailure("Google Cloud accounts are busy. Retry migration.") }
        let db = try GoogleCredentialDatabase(source, table: "credentials")
        let cacheURL = directory.appendingPathComponent("access_tokens.db")
        let cache = FileManager.default.fileExists(atPath: cacheURL.path) ? try GoogleCredentialDatabase(cacheURL, table: "access_tokens") : nil
        let index = directory.appendingPathComponent("irnbru_accounts.json")
        var accounts = Set<String>()
        if FileManager.default.fileExists(atPath: index.path) {
            let data = try Data(contentsOf: index)
            guard data.count <= 65536 else { throw AuthorizationFailure("Invalid Google Cloud account index.") }
            accounts = Set(try JSONDecoder().decode([String].self, from: data))
        }
        var records: [(account: String, data: Data, fields: [String: Any])] = []
        try db.statement("SELECT account_id, value FROM credentials") { row in
            let bytes = try GoogleCredentialDatabase.bytes(row, column: 1)
            guard var fields = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else {
                throw AuthorizationFailure("Invalid Google Cloud credential record.")
            }
            guard fields["type"] as? String == "authorized_user" else { return }
            // Older SDKs omitted the default universe from their user records.
            if fields["universe_domain"] == nil { fields["universe_domain"] = "googleapis.com" }
            if fields["rapt_token"] == nil { fields["rapt_token"] = NSNull() }
            let data = try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys, .withoutEscapingSlashes])
            try GcloudContext.validateCredential(String(decoding: data, as: UTF8.self))
            guard fields["client_id"] as? String == "32555940559.apps.googleusercontent.com",
                  fields["client_secret"] as? String == "ZmssLNjJy2998hD4CTg2ejr2",
                  fields["scopes"] == nil || fields["scopes"] is NSNull || fields["scopes"] is [String],
                  fields["rapt_token"] == nil || fields["rapt_token"] is NSNull || fields["rapt_token"] is String else {
                throw AuthorizationFailure("Unsupported Google Cloud OAuth client or credential fields.")
            }
            guard let account = String(data: try GoogleCredentialDatabase.bytes(row, column: 0), encoding: .utf8),
                  !account.isEmpty, account.utf8.count <= 240, account.rangeOfCharacter(from: .controlCharacters) == nil,
                  !account.contains("/"), !account.contains(":"), !account.contains("#"), account != ".", account != ".." else {
                throw AuthorizationFailure("Unsupported Google Cloud account identifier.")
            }
            accounts.insert(account)
            guard accounts.count <= 128 else { throw AuthorizationFailure("Too many Google Cloud accounts.") }
            records.append((account, data, fields))
        }
        guard !records.isEmpty else { throw AuthorizationFailure("No Google Cloud user login. Sign in again.") }
        let encoded = try JSONEncoder().encode(accounts.sorted())
        guard encoded.count <= 65536 else { throw AuthorizationFailure("Google Cloud account index is too large.") }
        for record in records { try save(record.data, GcloudContext.key(for: record.account)) }
        try encoded.write(to: index, options: .atomic)
        let cleanup = confirmCleanup()
        if cleanup {
            for record in records {
                try cleanGoogleLegacyFiles(directory: directory, account: record.account, credential: record.fields)
                try cache?.statement("DELETE FROM access_tokens WHERE account_id = ? COLLATE BINARY", argument: record.account)
                try db.statement("DELETE FROM credentials WHERE account_id = ? COLLATE BINARY", argument: record.account)
            }
            try cache?.statement("COMMIT")
            try db.statement("COMMIT")
        }
        var warnings: [String] = []
        do {
            for (database, table) in [(db, "credentials"), (cache, "access_tokens")] {
                try database?.statement("SELECT 1 FROM \(table) LIMIT 1") { _ in
                    warnings.append("Google Cloud records remain in \(table).db.")
                }
            }
        } catch { warnings.append("Couldn’t verify the Google Cloud databases.") }
        if FileManager.default.fileExists(atPath: directory.appendingPathComponent("application_default_credentials.json").path) {
            warnings.append("Application Default Credentials remain separate.")
        }
        if let warning = googleLogAudit(directory: directory, redact: cleanup) { warnings.append(warning) }
        return warnings.isEmpty ? nil : warnings.joined(separator: " ")
    }

    // Foundation abbreviates /private/var back to /var. SQLite's NOFOLLOW also checks ancestors.
    private static func resolvedPath(_ url: URL) throws -> URL {
        guard let path = realpath(url.path, nil) else { throw AuthorizationFailure("Cannot resolve the Google Cloud configuration path.") }
        defer { free(path) }
        return URL(fileURLWithFileSystemRepresentation: path, isDirectory: url.hasDirectoryPath, relativeTo: nil)
    }

    private static func cleanGoogleLegacyFiles(directory: URL, account: String, credential: [String: Any]) throws {
        let legacy = directory.appendingPathComponent("legacy_credentials").appendingPathComponent(account)
        guard let token = credential["refresh_token"] as? String,
              let client = credential["client_id"] as? String, let secret = credential["client_secret"] as? String else {
            throw AuthorizationFailure("Invalid Google OAuth credential.")
        }
        for name in ["adc.json", ".boto", "singlestore_bq.json"] {
            let file = legacy.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            guard try resolvedPath(file).path == file.path else {
                throw AuthorizationFailure("Review the redirected Google Cloud legacy credential before retrying.")
            }
            let data = try Data(contentsOf: file)
            let matches: Bool
            if name == ".boto" {
                let template = "[OAuth2]\nclient_id = \(client)\nclient_secret = \(secret)\n\n[Credentials]\ngs_oauth2_refresh_token = \(token)"
                matches = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .newlines) == template
            } else {
                let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                matches = fields?["refresh_token"] as? String == token
            }
            guard matches, try Data(contentsOf: file) == data else {
                throw AuthorizationFailure("Review the different legacy credential in \(name) for \(account) before retrying migration.")
            }
            try FileManager.default.removeItem(at: file)
        }
    }
}

private final class GoogleCredentialDatabase {
    let db: OpaquePointer
    init(_ file: URL, table: String, readOnly: Bool = false) throws {
        var pointer: OpaquePointer?
        guard sqlite3_open_v2(file.path, &pointer, (readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE) | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK, let pointer else {
            sqlite3_close(pointer)
            throw AuthorizationFailure("Cannot open the Google Cloud credential database.")
        }
        db = pointer
        try statement("PRAGMA trusted_schema=OFF")
        if !readOnly {
            try statement("PRAGMA secure_delete=ON")
            try statement("BEGIN IMMEDIATE")
        }
        var ordinaryTable = false
        try statement("SELECT 1 FROM pragma_table_list WHERE schema = 'main' AND type = 'table' AND name = ?", argument: table) { _ in ordinaryTable = true }
        guard ordinaryTable else { throw AuthorizationFailure("Unexpected Google Cloud database schema.") }
        try statement("SELECT 1 FROM sqlite_schema WHERE type = 'trigger' AND tbl_name = ? COLLATE NOCASE", argument: table) { _ in
            throw AuthorizationFailure("Unexpected Google Cloud database trigger.")
        }
    }
    deinit { sqlite3_close(db) } // An unfinished transaction rolls back on close.

    func statement(_ sql: String, argument: String? = nil, row: (OpaquePointer) throws -> Void = { _ in }) throws {
        var statement: OpaquePointer?
        let failure = AuthorizationFailure("Cannot migrate the Google Cloud database. Close other gcloud processes and check the database format.")
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure }
        defer { sqlite3_finalize(statement) }
        if let argument {
            guard sqlite3_bind_text(statement, 1, argument, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK else { throw failure }
        }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_DONE: return
            case SQLITE_ROW: try row(statement)
            default: throw failure
            }
        }
    }
    static func bytes(_ row: OpaquePointer, column: Int32) throws -> Data {
        let size = Int(sqlite3_column_bytes(row, column))
        guard size > 0, size <= 65536, let bytes = sqlite3_column_blob(row, column) else { throw AuthorizationFailure("Invalid Google Cloud database record.") }
        return Data(bytes: bytes, count: size)
    }
}
