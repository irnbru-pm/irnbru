import Foundation
import Testing
@testable import IrnBruAuthorization

struct CloudLoginMigrationTests {
    typealias Migration = CloudLoginMigration
    let firebase = #"{"user":{"email":"first@example.invalid"},"tokens":{"refresh_token":"one"},"additionalAccounts":[{"user":{"email":"second@example.invalid"},"tokens":{"refresh_token":"two"}}],"activeAccounts":{"/app":"second@example.invalid"},"unrelated":42}"#
    let vercel = #"{"token":"fixture","refreshToken":"refresh","expiresAt":1800000000,"userId":"fixture","cachedUser":{"id":"fixture"},"// Note":"keep","// Docs":"docs"}"#
    let token = "sbp_" + String(repeating: "a", count: 40)

    @Test func supabaseReadsThroughSecurityTool() throws {
        let script = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("irnbru-security-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: script) }
        try "#!/bin/sh\n[ \"$1\" = find-generic-password ] && [ \"$2\" = -s ] && [ \"$3\" = 'Supabase CLI' ] && [ \"$4\" = -a ] && [ \"$5\" = supabase ] && [ \"$6\" = -w ] || exit 1\nprintf '%s\\n' 'go-keyring-base64:c2JwX2FiYw=='\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let value = try LegacyKeychainRead.password(service: "Supabase CLI", account: "supabase", executable: script.path)
        #expect(value == "go-keyring-base64:c2JwX2FiYw==")
        #expect(try LegacyKeychainRead.passwordIfPresent(service: "Supabase CLI", account: "supabase", executable: script.path) == value)
        #expect(throws: (any Error).self) {
            try LegacyKeychainRead.password(service: "Supabase CLI", account: "other", executable: script.path)
        }
    }

    @Test func absentSupabaseKeychainItem() throws {
        let script = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("irnbru-security-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: script) }
        try "#!/bin/sh\nexit 44\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        #expect(try LegacyKeychainRead.passwordIfPresent(service: "Supabase CLI", account: "supabase", executable: script.path) == nil)
    }

    @Test func postHogCleanupUsesSecurityTool() throws {
        let script = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("irnbru-security-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: script) }
        try "#!/bin/sh\n[ \"$1\" = delete-generic-password ] && [ \"$2\" = -s ] && [ \"$3\" = com.posthog.hog ] && [ \"$4\" = -a ] && [ \"$5\" = 'https://us.posthog.com#42' ] || exit 1\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        try LegacyKeychainRead.deletePassword(service: "com.posthog.hog", account: "https://us.posthog.com#42", executable: script.path)
        #expect(throws: (any Error).self) {
            try LegacyKeychainRead.deletePassword(service: "com.posthog.hog", account: "other", executable: script.path)
        }
    }

    @Test func vercelCachedUser() throws {
        let source = #"{"token":"fixture","cachedUser":{"id":"example"}}"#
        let login = try Migration.vercelLogin(source)
        let protected = try Migration.object(String(decoding: login.value, as: UTF8.self))
        #expect((protected["cachedUser"] as? [String: String])?["id"] == "example")
        #expect(try Migration.object(String(decoding: login.cleaned, as: UTF8.self)).isEmpty)
        #expect(throws: (any Error).self) { try Migration.vercelLogin(#"{"token":"fixture","cachedUser":"invalid"}"#) }
    }

    @Test func sharedAccounts() throws {
        let login = try Migration.firebaseLogin(firebase)
        let protected = try Migration.object(String(decoding: login.value, as: UTF8.self))
        #expect((protected["additionalAccounts"] as? [Any])?.count == 1)
        #expect(protected["user"] != nil && protected["activeAccounts"] == nil)
        let prefs = try JSONDecoder().decode([String: [String: String]].self, from: #require(login.projects))
        #expect(prefs["activeAccounts"]?["/app"] == "second@example.invalid")
        for bad in [firebase.replacingOccurrences(of: "second", with: "first"),
                    firebase.replacingOccurrences(of: "two", with: ""),
                    firebase.replacingOccurrences(of: "unrelated", with: "tempLoginState")] {
            #expect(throws: (any Error).self) { try Migration.firebaseLogin(bad) }
        }
        for bad in [#"{"token":"a","token":"b"}"#, #"{"token":"a","refreshToken":null}"#, #"{"token":"a","tokenSource":"env"}"#] {
            #expect(throws: (any Error).self) { try Migration.vercelLogin(bad) }
        }
        #expect(try Migration.vercel.account(home: "/one") != Migration.vercel.account(home: "/two"))
    }

    @Test(arguments: [Migration.firebase, .vercel, .supabase])
    func cleanup(tool: Migration) throws {
        let dir = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = URL(fileURLWithPath: dir.path + tool.sourcePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = Data((tool == .firebase ? firebase : tool == .vercel ? vercel : token).utf8)
        try original.write(to: url)
        var saved: Data?
        var items = [Migration.LocalLoginItem(reference: Data([1]), value: "go-keyring-base64:" + original.base64EncodedString())]
        func run(_ confirm: () -> Bool) throws -> String? {
            try tool.migrate(home: dir.path, insert: { data, _ in saved = saved ?? data },
                read: { _ in saved }, didSave: {}, confirmCleanup: confirm,
                items: { items }, remove: { item in items.removeAll { $0.reference == item.reference } })
        }
        #expect(try run { false } == nil)
        #expect(try Data(contentsOf: url) == original)
        let verified = try #require(saved)
        saved = Data("{}".utf8)
        #expect(throws: (any Error).self) { try run { true } }
        saved = verified
        #expect(try run { try? Data("changed".utf8).write(to: url); return true } != nil)
        #expect(try Data(contentsOf: url) == Data("changed".utf8))
        #expect(items.count == 1)
        try original.write(to: url)
        #expect(try run { true } == nil)
        if tool == .supabase {
            #expect(items.isEmpty && !FileManager.default.fileExists(atPath: url.path))
        } else {
            let cleaned = try Migration.object(String(contentsOf: url, encoding: .utf8))
            #expect(Set(cleaned.keys) == (tool == .firebase ? ["activeAccounts", "unrelated"] : ["// Note", "// Docs"]))
        }
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: dir)
        #expect(throws: (any Error).self) { try run { true } }
    }

    @Test func supabaseConflictsAndDenial() {
        let item = Migration.LocalLoginItem(reference: Data(), value: token)
        #expect(throws: (any Error).self) { try Migration.supabaseLogin(token.replacingOccurrences(of: "a", with: "b"), [item]) }
        #expect(throws: (any Error).self) {
            try Migration.supabase.migrate(home: "/missing", insert: { _, _ in Issue.record("Unexpected write") },
                read: { _ in nil }, didSave: {}, confirmCleanup: { true }, items: { throw CancellationError() })
        }
    }
}
