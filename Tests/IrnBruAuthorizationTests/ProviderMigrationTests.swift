import CryptoKit
import Foundation
import Testing
@testable import IrnBruAuthorization

struct ProviderMigrationTests {
    typealias Migration = CloudLoginMigration
    let tenant = "11111111-1111-1111-1111-111111111111"
    let hog = #"{"other":true,"logins":{"https://us.posthog.com":{"42":{"projectId":"42","host":"https://us.posthog.com","type":"oauth","store":"keychain","loginId":"test","expiresAt":123,"scopes":["read"]}}}}"#
    let cf = #"{"oauth_token":"fixture","expiration_time":"2024-01-01T00:00:00.000Z","refresh_token":"renew","scopes":["read"]}"#
    let ocean = """
    access-token: doo_v1_test
    context: default
    oauth-tokens:
      default:
        issuer: https://cloud.digitalocean.com
        client-id: 2446a57f71830bf88511fa3e3920d471124084d06b8befc24a4e406eaaeac170
        refresh-token: dor_v1_test
        scope: read write
        token-endpoint: https://cloud.digitalocean.com/v1/oauth/token
        expires-at: "2025-01-01T00:00:00Z"
      other:
        refresh-token: dor_v1_other
    """
    var azure: String {
        #"{"Account":{"a":{"environment":"login.windows.net","username":"test@example.invalid","home_account_id":"one","realm":"\#(tenant)"}},"RefreshToken":{"r":{"environment":"login.windows.net","client_id":"04b07795-8ddb-461a-bbee-02f9e1bf7b46","home_account_id":"one","secret":"fixture","credential_type":"RefreshToken"}}}"#
    }

    @Test func azureOrganizationsWithoutSubscriptions() throws {
        let owner = "22222222-2222-2222-2222-222222222222." + tenant
        let source = azure.replacingOccurrences(of: tenant, with: "organizations")
            .replacingOccurrences(of: "one", with: owner)
        let login = try Migration.azureLogin(source, profile: #"{"subscriptions":[]}"#)
        let profile = try Migration.object(String(decoding: #require(login.projects), as: UTF8.self))
        let rows = try #require(profile["subscriptions"] as? [[String: Any]])
        #expect(rows.count == 1)
        #expect(rows.first?["tenantId"] as? String == tenant)
        #expect(rows.first?["id"] as? String == tenant)
        #expect(String(decoding: login.value, as: UTF8.self).contains("organizations"))
        for bad in ["one", "bad." + tenant, owner + ".extra", String(owner.prefix(37)) + "bad"] {
            #expect(throws: (any Error).self) {
                try Migration.azureLogin(source.replacingOccurrences(of: owner, with: bad), profile: "")
            }
        }
    }

    @Test func wholeAzureCache() throws {
        let login = try Migration.azureLogin(azure, profile: "")
        let profile = try Migration.object(String(decoding: #require(login.projects), as: UTF8.self))
        let rows = try #require(profile["subscriptions"] as? [[String: Any]])
        #expect(rows.first?["tenantId"] as? String == tenant)
        #expect(rows.first?["isDefault"] as? Bool == true)
        let second = azure.replacingOccurrences(of: "login.windows.net", with: "untrusted.invalid")
        for unsupported in [second, azure.replacingOccurrences(of: "04b07795", with: "11111111"),
                            azure.replacingOccurrences(of: "one\",\"secret", with: "two\",\"secret")] {
            #expect(throws: (any Error).self) { try Migration.azureLogin(unsupported, profile: "") }
        }
        #expect(throws: (any Error).self) { try Migration.azureLogin(azure, profile: #"{"subscriptions":[{}]}"#) }
    }

    @Test func oceanPair() throws {
        let login = try Migration.digitalOceanLogin(ocean)
        let session = try Migration.object(String(decoding: login.value, as: UTF8.self))
        #expect((session["oauth"] as? [String: String])?["RefreshToken"] == "dor_v1_test")
        #expect(String(decoding: login.cleaned, as: UTF8.self) == "context: default\noauth-tokens:\n  other:\n    refresh-token: dor_v1_other")
        let personal = try Migration.digitalOceanLogin("access-token: dop_v1_personal\ncontext: default")
        #expect(String(decoding: personal.cleaned, as: UTF8.self) == "context: default")
        for bad in [ocean + "\naccess-token: dop_v1_duplicate", "access-token: doo_v1_incomplete",
                    ocean.replacingOccurrences(of: "cloud.digitalocean.com", with: "other.invalid"),
                    ocean.replacingOccurrences(of: "doo_v1", with: "dop_v1")] {
            #expect(throws: (any Error).self) { try Migration.digitalOceanLogin(bad) }
        }
    }

    @Test func boundedProject() throws {
        let project = try Migration.PostHogProject(hog)
        #expect(project.item == "https://us.posthog.com#42")
        #expect(CloudSessionContext.profile(forKey: project.key) == "us.posthog.com.42")
        for bad in [hog.replacingOccurrences(of: "us.posthog.com", with: "custom.invalid"),
                    hog.replacingOccurrences(of: "42", with: "042"),
                    hog.replacingOccurrences(of: "\"42\":", with: "\"43\":{},\"42\":")] {
            #expect(throws: (any Error).self) { try Migration.PostHogProject(bad) }
        }
        #expect(throws: (any Error).self) { try project.login(nil) }
        #expect(throws: (any Error).self) { try Migration.cloudflareLogin(#"{"apiToken":"unsupported"}"#) }
    }

    @Test(arguments: [Migration.az, .cf, .doctl, .hog])
    func verifiedRemoval(tool: Migration) throws {
        let home = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let file = URL(fileURLWithPath: home.path + tool.sourcePath)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = Data((tool == .az ? azure : tool == .cf ? cf : tool == .hog ? hog : ocean).utf8)
        try original.write(to: file)
        var item: Migration.LocalLoginItem? = .init(reference: Data([1]), value: #"{"accessToken":"pha_test","refreshToken":"phr_test"}"#)
        var saved: Data?
        let project = tool == .hog ? try Migration.postHogProject(home: home.path) : nil
        func run(_ cleanup: () -> Bool) throws -> String? {
            try tool.migrate(home: home.path, reviewedProject: project, insert: { value, _ in saved = saved ?? value },
                read: { _ in saved }, didSave: {}, confirmCleanup: cleanup,
                projectItem: { name in
                    #expect(name == project)
                    return item
                }, remove: { ref in
                    #expect(ref.reference == item?.reference)
                    item = nil
                })
        }
        #expect(try run { false } == nil)
        #expect(try Data(contentsOf: file) == original)
        #expect(try run { try? Data("changed".utf8).write(to: file); return true } != nil)
        #expect(try Data(contentsOf: file) == Data("changed".utf8))
        #expect(item != nil)
        try original.write(to: file)
        #expect(try run { true } == nil)
        #expect(try Data(contentsOf: file) != original)
        #expect((item == nil) == (tool == .hog))
    }

    @Test func encryptedCloudflareDefault() throws {
        let home = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let file = URL(fileURLWithPath: home.path + Migration.cf.sourcePath.replacingOccurrences(of: ".json", with: ".enc"))
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let key = Data(repeating: 7, count: 32)
        let nonce = try AES.GCM.Nonce(data: Data(repeating: 3, count: 12))
        let box = try AES.GCM.seal(Data(cf.utf8), using: SymmetricKey(data: key), nonce: nonce)
        let envelope: [String: Any] = ["v": 1, "alg": "AES-256-GCM", "iv": Data(nonce).base64EncodedString(),
                                       "tag": box.tag.base64EncodedString(), "ciphertext": box.ciphertext.base64EncodedString()]
        let original = try JSONSerialization.data(withJSONObject: envelope)
        try original.write(to: file)
        var keyEnvelope: String? = #"{"v":1,"key":"\#(key.base64EncodedString())","created":"2026-12-30T00:00:00.000Z"}"#
        var saved: Data?
        func run(_ cleanup: () -> Bool) throws -> String? {
            try Migration.cf.migrate(home: home.path, insert: { data, _ in saved = data }, read: { _ in saved },
                                     didSave: {}, confirmCleanup: cleanup, cfKey: { keyEnvelope },
                                     removeCfKey: { keyEnvelope = nil })
        }
        #expect(try run { false } == nil)
        #expect(try Data(contentsOf: file) == original)
        #expect(try run { keyEnvelope = #"{"v":1,"key":"\#(Data(repeating: 8, count: 32).base64EncodedString())"}"#; return true } != nil)
        #expect(try Data(contentsOf: file) == original)
        keyEnvelope = #"{"v":1,"key":"\#(key.base64EncodedString())"}"#
        #expect(try run { true } == nil)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(keyEnvelope == nil)
        #expect(throws: (any Error).self) {
            try Migration.cloudflareEncryptedLogin(String(decoding: original, as: UTF8.self),
                                                    keyEnvelope: #"{"v":1,"key":"\#(Data(repeating: 8, count: 32).base64EncodedString())"}"#)
        }
    }

    @Test func postHogRemovalFailureNamesStage() throws {
        let home = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let file = URL(fileURLWithPath: home.path + Migration.hog.sourcePath)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(hog.utf8).write(to: file)
        let project = try Migration.postHogProject(home: home.path)
        let item = Migration.LocalLoginItem(reference: Data([1]), value: #"{"accessToken":"pha_test","refreshToken":"phr_test"}"#)
        var saved: Data?
        let warning = try Migration.hog.migrate(home: home.path, reviewedProject: project,
            insert: { value, _ in saved = value }, read: { _ in saved }, didSave: {}, confirmCleanup: { true },
            projectItem: { _ in item }, remove: { _ in throw CancellationError() })
        #expect(warning?.contains("Keychain removal failed") == true)
        #expect(try Data(contentsOf: file) == Data(hog.utf8))
    }
}
