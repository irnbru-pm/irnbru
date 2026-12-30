import Foundation
import Testing
@testable import IrnBruAuthorization

struct CloudLoginMigrationTests {
    typealias Migration = CloudLoginMigration
    let firebase = #"{"user":{"email":"first@example.invalid"},"tokens":{"refresh_token":"one"},"additionalAccounts":[{"user":{"email":"second@example.invalid"},"tokens":{"refresh_token":"two"}}],"activeAccounts":{"/app":"second@example.invalid"},"unrelated":42}"#
    let vercel = #"{"token":"fixture","refreshToken":"refresh","expiresAt":1800000000,"userId":"fixture","cachedUser":{"id":"fixture"},"// Note":"keep","// Docs":"docs"}"#
    let token = "sbp_" + String(repeating: "a", count: 40)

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
                items: { items }, remove: { ref in items.removeAll { $0.reference == ref } })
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
