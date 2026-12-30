import Foundation
import Testing
@testable import IrnBruAuthorization

struct FlyRailwayMigrationTests {
    typealias Migration = CloudLoginMigration
    let fly = "region: iad\nlast_login: 2025-01-01T00:00:00.123456789Z\naccess_token: 'FlyV1 synthetic=='\nother: true\n"
    let railway = #"{"editor":"custom","projects":{"/app":{"projectPath":"/app","project":"example","extra":"private"}},"user":{"id":"me","token":null,"accessToken":"abc","refreshToken":"xyz","tokenExpiresAt":1}}"#

    @Test func rejectsAmbiguousSources() {
        for source in [fly + fly, "  access_token: nested", "access_token: |", "access_token: null", "access_token: @av"] {
            #expect(throws: (any Error).self) { try Migration.flyLogin(source + "\nlast_login: 2024-01-01T00:00:00Z") }
        }
        for fields in [#""token":"@av""#, #""accessToken":"partial""#, #""token":"a","token":"b""#,
                       #""token":"old","refreshToken":"new""#, #""token":"old","secret":"unknown""#] {
            #expect(throws: (any Error).self) { try Migration.railwayLogin("{\"user\":{\(fields)}}") }
        }
    }

    @Test func flyPreservesOriginalLoginAge() throws {
        for stamp in ["2024-01-02T03:04:05Z", "2024-01-02T03:04:05.123456789-05:00"] {
            let login = try Migration.flyLogin("access_token: synthetic\nlast_login: \(stamp)\n")
            #expect(login.flyLoginTime == stamp)
        }
        for field in ["", "last_login: never", "last_login: 2999-01-01T00:00:00Z",
                      "  last_login: 2024-01-01T00:00:00Z", "last_login: 2024-01-01T00:00:00Z # extra",
                      "last_login: 2024-01-01T00:00:00Z\nlast_login: 2024-01-02T00:00:00Z"] {
            #expect(throws: AuthorizationFailure.self) {
                try Migration.flyLogin("access_token: synthetic\n" + field)
            }
        }
    }

    @Test func flyKeepsOriginalIfManagedConfigurationChanges() throws {
        let home = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        let source = home.appendingPathComponent(".fly/config.yml")
        let config = home.appendingPathComponent(".fly/irnbru/config.yml")
        try fm.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: home) }
        try Data(fly.utf8).write(to: source)
        let other = Data("region: syd\n".utf8)
        func run(_ confirm: () -> Bool) throws -> String? {
            try Migration.fly.migrate(home: home.path, insert: { _, _ in },
                                      read: { _ in Data("FlyV1 synthetic==".utf8) },
                                      didSave: {}, confirmCleanup: confirm)
        }
        let changed = try run {
            try? other.write(to: config)
            return true
        }
        #expect(changed != nil)
        let conflict = try run {
            Issue.record("Cleanup offered with conflicting Fly settings")
            return true
        }
        #expect(conflict != nil)
        #expect(try Data(contentsOf: source) == Data(fly.utf8))
        #expect(try Data(contentsOf: config) == other)
    }

    @Test func railwayUserAndProjectSeparation() throws {
        let login = try Migration.railwayLogin(railway)
        #expect(String(decoding: login.value, as: UTF8.self) == #"{"accessToken":"abc","id":"me","refreshToken":"xyz","tokenExpiresAt":1}"#)
        let legacy = try Migration.railwayLogin(#"{"user":{"token":"legacy"}}"#)
        #expect(String(decoding: legacy.value, as: UTF8.self) == #"{"token":"legacy"}"#)
        let projects = try #require(login.projects)
        #expect(String(decoding: projects, as: UTF8.self) == #"{"projects":{"/app":{"project":"example","projectPath":"/app"}},"user":{}}"#)
        let cleaned = try #require(JSONSerialization.jsonObject(with: login.cleaned) as? [String: Any])
        #expect(cleaned["user"] as? [String: String] == ["id": "me"])
        #expect(cleaned["editor"] as? String == "custom")
        #expect(String(decoding: login.cleaned, as: UTF8.self).contains("private"))
    }

    @Test(arguments: [Migration.fly, .railway])
    func cleanupRequiresVerifiedUnchangedLogin(_ tool: Migration) throws {
        let home = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(UUID().uuidString)
        let file = home.appendingPathComponent(tool == .fly ? ".fly/config.yml" : ".railway/config.json")
        let fm = FileManager.default
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: home) }
        let original = Data((tool == .fly ? fly : railway).utf8)
        try original.write(to: file)
        var saved: Data?
        var verified = false
        func run(_ confirm: () -> Bool) throws -> String? {
            verified = false
            return try tool.migrate(home: home.path, insert: { data, _ in
                if saved == nil { saved = data }
            }, read: { _ in saved }, didSave: { verified = true }, confirmCleanup: {
                #expect(verified)
                return confirm()
            })
        }
        let first = try run { false }
        #expect(first == nil)
        #expect(try Data(contentsOf: file) == original)
        if tool == .fly {
            #expect(saved == Data("FlyV1 synthetic==".utf8))
            let config = home.appendingPathComponent(".fly/irnbru/config.yml")
            #expect(try Data(contentsOf: config) == Data("last_login: 2025-01-01T00:00:00.123456789Z\n".utf8))
            #expect(try fm.attributesOfItem(atPath: config.path)[.posixPermissions] as? Int == 0o600)
        } else {
            let projects = home.appendingPathComponent(".railway-irnbru/config.json")
            #expect(try Data(contentsOf: projects) == Migration.railwayLogin(railway).projects)
            try Data("existing".utf8).write(to: projects)
        }
        let valid = saved
        let changed = try run { saved = Data("other".utf8); return true }
        #expect(changed != nil)
        #expect(try Data(contentsOf: file) == original)
        #expect(throws: (any Error).self) { try run { true } }
        #expect(!verified)
        saved = valid
        let modified = try run { try? Data("updated".utf8).write(to: file); return true }
        #expect(modified != nil)
        #expect(try Data(contentsOf: file) == Data("updated".utf8))
        try original.write(to: file)
        _ = try run { true }
        if tool == .fly {
            #expect(try Data(contentsOf: file) == Data("region: iad\nlast_login: 2025-01-01T00:00:00.123456789Z\nother: true\n".utf8))
        } else {
            #expect(try Data(contentsOf: file) == Migration.railwayLogin(railway).cleaned)
            #expect(try Data(contentsOf: home.appendingPathComponent(".railway-irnbru/config.json")) == Data("existing".utf8))
        }
        #expect(try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
    }
}
