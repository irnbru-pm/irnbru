import Foundation
import Testing
@testable import IrnBruAuthorization

struct FlyRailwayMigrationTests {
    typealias Migration = FlyRailwayMigration
    let fly = "region: iad\naccess_token: 'FlyV1 synthetic=='\nother: true\n"
    let railway = #"{"editor":"custom","projects":{"/app":{"projectPath":"/app","project":"example","extra":"private"}},"user":{"id":"me","token":null,"accessToken":"abc","refreshToken":"xyz","tokenExpiresAt":1}}"#

    @Test func rejectsAmbiguousSources() {
        for source in [fly + fly, "  access_token: nested", "access_token: |", "access_token: null", "access_token: @av"] {
            #expect(throws: (any Error).self) { try Migration.flyLogin(source) }
        }
        for fields in [#""token":"@av""#, #""accessToken":"partial""#, #""token":"a","token":"b""#,
                       #""token":"old","refreshToken":"new""#, #""token":"old","secret":"unknown""#] {
            #expect(throws: (any Error).self) { try Migration.railwayLogin("{\"user\":{\(fields)}}") }
        }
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
            #expect(try Data(contentsOf: file) == Data("region: iad\nother: true\n".utf8))
        } else {
            #expect(try Data(contentsOf: file) == Migration.railwayLogin(railway).cleaned)
            #expect(try Data(contentsOf: home.appendingPathComponent(".railway-irnbru/config.json")) == Data("existing".utf8))
        }
        #expect(try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
    }
}
