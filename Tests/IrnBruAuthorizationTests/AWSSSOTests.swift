import Foundation
import Security
import Testing
@testable import IrnBruAuthorization

private let ssoConfig = """
[profile work]
sso_session = company
sso_account_id = 123456789012
sso_role_name = Developer
region = eu-west-1
[sso-session company]
sso_start_url = https://example.awsapps.com/start
sso_region = us-east-1
sso_registration_scopes = sso:account:access
"""

@Test func awsSSOProfilesBindSessionAuthorityAndRejectMixedProviders() throws {
    let chain = try AWSProfileChain.parse(ssoConfig, selectedProfile: "work")
    let sso = try #require(chain.sso)
    #expect(chain.region == "eu-west-1")
    #expect(sso.region == "us-east-1")
    #expect(sso.accountID == "123456789012")
    let other = try AWSProfileChain.parse(ssoConfig.replacingOccurrences(of: "example.awsapps.com", with: "other.awsapps.com"), selectedProfile: "work")
    #expect(sso.sessionKey != other.sso?.sessionKey)
    let otherRole = try AWSProfileChain.parse(ssoConfig.replacingOccurrences(of: "Developer", with: "Reader"), selectedProfile: "work")
    #expect(sso.sessionKey == otherRole.sso?.sessionKey)
    for change in ["sso_session = absent", "sso_session = company\ncredential_process = unsafe", "sso_session = company\nrole_arn = role\nsource_profile = base", "sso_session = company\nmfa_serial = mfa"] {
        #expect(throws: AWSCredentialError.self) { try AWSProfileChain.parse(ssoConfig.replacingOccurrences(of: "sso_session = company", with: change), selectedProfile: "work") }
    }
    for (old, replacement) in [("https://example.awsapps.com/start", "http://evil.test"), ("us-east-1", "us-east-1.evil.test"), ("123456789012", "bad"), ("sso:account:access", "unsupported")] {
        #expect(throws: AWSCredentialError.self) { try AWSProfileChain.parse(ssoConfig.replacingOccurrences(of: old, with: replacement), selectedProfile: "work") }
    }
    let profiles = try AWSProfiles(config: ssoConfig, credentials: "[work]\naws_access_key_id=IGNORED\naws_secret_access_key=IGNORED")
    let row = try #require(profiles.rows(stored: []).first)
    #expect(row.kind == "IAM Identity Center" && !row.canStore && row.importDigest == nil)
    #expect(row.status == "No saved session")
    #expect(row.credentialDetails == "123456789012 / Developer")
    let session = try SecretSummary(attributes: [kSecAttrAccount as String: sso.sessionKey])
    #expect(profiles.rows(stored: [], ssoSessions: [sso.sessionKey: session]).first?.status == "Protected")
    #expect(throws: AWSCredentialError.self) { try profiles.credential("work") }
    #expect(!AWSInvocation.longLived(["iam", "list-users"], chain: chain))
}

@Test @MainActor func awsSSORolesSkipGetSessionTokenAndPreserveAssumeRole() async throws {
    let config = ssoConfig + "\n[profile production]\nsource_profile=work\nrole_arn=arn:aws:iam::123456789012:role/Production"
    let base = AWSCredentials(accessKeyID: "role", secretAccessKey: "secret", sessionToken: "session", expiration: Date().addingTimeInterval(3600))
    for selected in ["work", "production"] {
        let chain = try AWSProfileChain.parse(config, selectedProfile: selected)
        var actions: [String] = []
        let result = try await AWSCredentialIssuer.resolve(base, chain: chain, arguments: ["iam", "list-users"], processID: 1, validate: {}, mfa: { _ in Issue.record("Unexpected MFA"); return "" }, sts: { _, parameters, input in
            #expect(input == base); actions.append(parameters["Action"]!); return base
        })
        #expect(result == base)
        #expect(actions == (selected == "work" ? [] : ["AssumeRole"]))
    }
}

@Test func awsSSOControlCommandsAcceptOnlySupportedArguments() throws {
    for action in ["login", "logout"] {
        #expect(try AWSInvocation.ssoAction(["sso", action, "--profile", "work"]) == action)
        #expect(try AWSInvocation.ssoAction(["--profile=work", "sso", action]) == action)
        #expect(try AWSInvocation.ssoAction(["sso", action, "help"]) == nil)
        #expect(throws: AWSCredentialError.self) { try AWSInvocation.ssoAction(["sso", action, "--endpoint-url", "https://evil.test"]) }
    }
    #expect(try AWSInvocation.ssoAction(["sso", "list-accounts"]) == nil)
}

@MainActor private final class SSOFixture {
    var time = Date(timeIntervalSince1970: 2_000_000_000)
    var storage: [String: Data] = [:]
    var paths: [String] = []
    var opened = 0
    var sleeps: [Double] = []
    var tokenErrors: [String] = []
    var onRequest: (@MainActor (URLRequest) async throws -> Void)?
    var failWrite = false
    var returnedRefreshToken: String? = "rotated"
    var provider: AWSSSOProvider!
    init() {
    provider = AWSSSOProvider(read: { self.storage[$0] }, write: {
        if self.failWrite { throw AuthorizationFailure("Keychain unavailable") }
        self.storage[$0] = $1
    }, transport: { request in
        self.paths.append(request.url!.path)
        try await self.onRequest?(request)
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let result: [String: Any]
        switch request.url!.path {
        case "/client/register":
            #expect(body["scopes"] as? [String] == ["sso:account:access"])
            result = ["clientId": "client", "clientSecret": "client-secret", "clientSecretExpiresAt": self.time.addingTimeInterval(86400).timeIntervalSince1970]
        case "/device_authorization":
            result = ["deviceCode": "device", "userCode": "ABCD-EFGH", "verificationUriComplete": "https://example.awsapps.com/verify?user_code=ABCD-EFGH", "expiresIn": 600, "interval": 2]
        case "/token":
            if !self.tokenErrors.isEmpty { throw AWSSSOServiceError(code: self.tokenErrors.removeFirst()) }
            var token: [String: Any] = ["accessToken": "access", "expiresIn": 3600]
            if let refresh = self.returnedRefreshToken { token["refreshToken"] = refresh }
            result = token
        case "/federation/credentials":
            #expect(request.value(forHTTPHeaderField: "x-amz-sso_bearer_token") == "access")
            #expect(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == "123456789012")
            result = ["roleCredentials": ["accessKeyId": "key", "secretAccessKey": "secret", "sessionToken": "session", "expiration": self.time.addingTimeInterval(3600).timeIntervalSince1970 * 1000]]
        default: throw AuthorizationFailure("Unexpected URL")
        }
        return try JSONSerialization.data(withJSONObject: result)
    }, openBrowser: { _, code in #expect(code == "ABCD-EFGH"); self.opened += 1 }, now: { self.time }, sleep: {
        self.sleeps.append($0); self.time.addTimeInterval($0); await Task.yield()
    })
    }
    func profile() throws -> AWSSSOProfile { try #require(AWSProfileChain.parse(ssoConfig, selectedProfile: "work").sso) }
    func seed(expired: Bool = true) throws {
        let session = AWSSSOSession(accessToken: "access", refreshToken: "refresh", expiration: time.addingTimeInterval(expired ? -1 : 3600), clientId: "client", clientSecret: "client-secret", clientSecretExpiresAt: time.addingTimeInterval(86400))
        storage[try profile().sessionKey] = try JSONEncoder().encode(session)
    }
}

@Test @MainActor func awsSSOBrowserLoginPollsAndOnlyReleasesRoleCredentials() async throws {
    let f = SSOFixture(); f.tokenErrors = ["AuthorizationPendingException", "SlowDownException"]
    let profile = try f.profile()
    let result = try await f.provider.credentials(profile, validate: {})
    #expect(f.opened == 1)
    #expect(f.sleeps == [2, 2, 7])
    #expect(result.accessKeyID == "key" && result.sessionToken == "session")
    let json = String(decoding: try result.credentialProcessJSON(), as: UTF8.self)
    #expect(!json.contains("refresh") && !json.contains("client-secret") && !json.contains("access\""))
    let saved = try JSONDecoder().decode(AWSSSOSession.self, from: #require(f.storage[profile.sessionKey]))
    #expect(saved.refreshToken == "rotated")
    _ = try await f.provider.credentials(profile, validate: {})
    #expect(f.opened == 1 && f.paths.filter { $0 == "/token" }.count == 3)
}

@Test @MainActor func awsSSORefreshUsesExpiredAccessTokensRefreshMaterial() async throws {
    let f = SSOFixture(); try f.seed()
    f.onRequest = { request in
        if request.url?.path == "/token" {
            let data = try #require(request.httpBody)
            let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
            #expect(body["grantType"] == "refresh_token" && body["refreshToken"] == "refresh")
        }
    }
    _ = try await f.provider.credentials(f.profile(), validate: {})
    #expect(f.opened == 0 && f.paths == ["/token", "/federation/credentials"])
    let saved = try JSONDecoder().decode(AWSSSOSession.self, from: #require(f.storage[f.profile().sessionKey]))
    #expect(saved.refreshToken == "rotated" && saved.expiration > f.time)
}

@Test @MainActor func awsSSOInvalidRefreshSignsInButNetworkErrorsPreserveSession() async throws {
    let f = SSOFixture(); try f.seed(); f.tokenErrors = ["InvalidGrantException"]
    _ = try await f.provider.credentials(f.profile(), validate: {})
    #expect(f.opened == 1)
    let g = SSOFixture(); try g.seed(); let before = g.storage
    g.onRequest = { _ in throw URLError(.notConnectedToInternet) }
    await #expect(throws: URLError.self) { try await g.provider.credentials(g.profile(), validate: {}) }
    #expect(g.storage == before && g.opened == 0)
}

@Test(arguments: ["HTTP400", "InvalidRequestException"])
@MainActor func awsSSORecoversRejectedRefreshInTheSameRequest(code: String) async throws {
    let fixture = SSOFixture()
    try fixture.seed()
    let before = fixture.storage
    fixture.tokenErrors = [code]
    fixture.onRequest = { request in
        if request.url?.path == "/client/register" { #expect(fixture.storage == before) }
    }

    _ = try await fixture.provider.credentials(fixture.profile(), validate: {})

    #expect(fixture.paths == ["/token", "/client/register", "/device_authorization", "/token", "/federation/credentials"])
    #expect(fixture.opened == 1 && fixture.storage != before)
}

@Test @MainActor func awsSSORejectedRefreshUsesStillValidAccessToken() async throws {
    let fixture = SSOFixture()
    try fixture.seed(expired: false)
    fixture.time.addTimeInterval(3500)
    let before = fixture.storage
    fixture.tokenErrors = ["HTTP400"]

    _ = try await fixture.provider.credentials(fixture.profile(), validate: {})

    #expect(fixture.paths == ["/token", "/federation/credentials"])
    #expect(fixture.opened == 0 && fixture.storage == before)
}

@Test @MainActor func awsSSOCanceledRefreshRecoveryPreservesSession() async throws {
    let fixture = SSOFixture()
    try fixture.seed()
    let before = fixture.storage
    fixture.tokenErrors = ["HTTP400"]
    fixture.onRequest = { request in
        if request.url?.path == "/device_authorization" { throw CancellationError() }
    }

    await #expect(throws: CancellationError.self) { try await fixture.provider.credentials(fixture.profile(), validate: {}) }

    #expect(fixture.storage == before && fixture.opened == 0)
}

@Test @MainActor func awsSSOExplicitLoginReplacesAnExistingSession() async throws {
    let fixture = SSOFixture()
    try fixture.seed(expired: false)
    let before = fixture.storage

    _ = try await fixture.provider.credentials(fixture.profile(), forceLogin: true, validate: {})

    #expect(fixture.paths == ["/client/register", "/device_authorization", "/token", "/federation/credentials"])
    #expect(fixture.opened == 1 && fixture.storage != before)
}

@Test @MainActor func awsSSOReportsRoleCredentialErrorWithoutClearingSession() async throws {
    let fixture = SSOFixture()
    try fixture.seed(expired: false)
    let before = fixture.storage
    fixture.onRequest = { _ in throw AWSSSOServiceError(code: "HTTP400") }

    do {
        _ = try await fixture.provider.credentials(fixture.profile(), validate: {})
        Issue.record("Expected an IAM Identity Center error.")
    } catch let error as AWSSSOServiceError {
        #expect(error.localizedDescription == "IAM Identity Center role credential retrieval failed (HTTP400).")
    }

    #expect(fixture.storage == before && fixture.opened == 0)
}

@Test @MainActor func awsSSORevocationAndStorageFailurePreventRelease() async throws {
    let f = SSOFixture(); try f.seed(); let before = f.storage
    var revoked = false
    f.onRequest = { _ in revoked = true }
    await #expect(throws: AuthorizationFailure.self) {
        try await f.provider.credentials(f.profile(), validate: { if revoked { throw AuthorizationFailure("Revoked") } })
    }
    #expect(f.storage == before && !f.paths.contains("/federation/credentials"))
    let g = SSOFixture(); g.failWrite = true
    await #expect(throws: AuthorizationFailure.self) { try await g.provider.credentials(g.profile(), validate: {}) }
    #expect(g.storage.isEmpty && !g.paths.contains("/federation/credentials"))
}

@Test @MainActor func awsSSOLogoutDuringRefreshCannotResurrectSession() async throws {
    let f = SSOFixture(); try f.seed()
    f.onRequest = { _ in try f.provider.logout(f.profile()) }
    await #expect(throws: AuthorizationFailure.self) { try await f.provider.credentials(f.profile(), validate: {}) }
    #expect(f.storage.isEmpty)
}

@Test @MainActor func awsSSOConcurrentRequestsRefreshOnce() async throws {
    let f = SSOFixture(); try f.seed()
    var second: Task<AWSCredentials, Error>?
    f.onRequest = { request in
        if request.url?.path == "/token" {
            second = Task { try await f.provider.credentials(f.profile(), validate: {}) }
            await Task.yield()
        }
    }
    _ = try await f.provider.credentials(f.profile(), validate: {})
    _ = try await #require(second).value
    #expect(f.paths.filter { $0 == "/token" }.count == 1)
    #expect(f.paths.filter { $0 == "/federation/credentials" }.count == 2)
}

@Test @MainActor func awsSSOWaiterChecksLivenessWithoutReverifying() async throws {
    let f = SSOFixture()
    try f.seed()
    var polls = 0
    var fullChecks = 0
    f.onRequest = { request in
        guard request.url?.path == "/token" else { return }
        await #expect(throws: CancellationError.self) {
            try await f.provider.credentials(f.profile(), whileWaiting: {
                polls += 1
                if polls == 3 { throw CancellationError() }
            }, validate: { fullChecks += 1 })
        }
    }
    _ = try await f.provider.credentials(f.profile(), validate: {})
    #expect(polls == 3)
    #expect(fullChecks == 0)
}

@Test @MainActor func awsSSORefreshRetainsTokenWhenAWSOmitsReplacement() async throws {
    let f = SSOFixture(); try f.seed(); f.returnedRefreshToken = nil
    _ = try await f.provider.credentials(f.profile(), validate: {})
    let data = try #require(f.storage[f.profile().sessionKey])
    #expect(try JSONDecoder().decode(AWSSSOSession.self, from: data).refreshToken == "refresh")
}

@Test @MainActor func awsSSOCanceledAndExpiredBrowserSignInStoresNothing() async throws {
    let f = SSOFixture()
    f.onRequest = { request in if request.url?.path == "/device_authorization" { throw CancellationError() } }
    await #expect(throws: CancellationError.self) { try await f.provider.credentials(f.profile(), validate: {}) }
    #expect(f.storage.isEmpty && f.opened == 0)
    let g = SSOFixture()
    g.onRequest = { request in
        if request.url?.path == "/token" { g.time.addTimeInterval(600); throw AWSSSOServiceError(code: "AuthorizationPendingException") }
    }
    await #expect(throws: AuthorizationFailure.self) { try await g.provider.credentials(g.profile(), validate: {}) }
    #expect(g.storage.isEmpty && g.opened == 1)
}

@Test @MainActor func awsSSORevocationBeforeRoleResponsePreventsRelease() async throws {
    let f = SSOFixture(); try f.seed(expired: false)
    var revoked = false
    f.onRequest = { _ in revoked = true }
    await #expect(throws: AuthorizationFailure.self) {
        try await f.provider.credentials(f.profile(), validate: { if revoked { throw AuthorizationFailure("Revoked") } })
    }
    #expect(f.paths == ["/federation/credentials"])
}

@Test func awsSSOApprovalNamesAccountRoleAndPortal() throws {
    let chain = try AWSProfileChain.parse(ssoConfig, selectedProfile: "work")
    let process = try ProcessExecution.capture(getpid())
    let evidence = ExecutionEvidence(kind: .aws, target: process, targetCodeHash: Data([1]), ancestors: [], launchers: [], arguments: ["sts", "get-caller-identity"], workingDirectory: "/")
    let request = try CredentialRequest(operation: .use, key: AWSProfiles.key("work"), credentialRevision: nil, evidence: evidence, tool: .aws, awsChain: chain)
    #expect(request.context.contains("123456789012") && request.context.contains("Developer") && request.context.contains("https://example.awsapps.com/start"))
    #expect(throws: AuthorizationFailure.self) { try CredentialRequest(operation: .use, key: AWSProfiles.key("different"), credentialRevision: nil, evidence: evidence, tool: .aws, awsChain: chain) }
}

@Test func onlySSOSetupGetsWritableConfiguration() {
    for args in [["configure", "sso"], ["--profile=work", "configure", "sso"],
                 ["configure", "sso", "--profile", "work", "--no-browser", "--use-device-code"]] {
        #expect(AWSInvocation.isSSOSetup(args))
    }
    for args in [["configure", "sso", "help"], ["sso", "login"], ["configure", "set"],
                 ["configure", "sso", "--endpoint-url", "https://example.com"],
                 ["configure", "sso", "--profile", "--debug"], ["--profile", "configure", "sso"],
                 ["configure", "sso", "--profile=a", "--profile=b"], ["sts", "get-caller-identity"]] {
        #expect(!AWSInvocation.isSSOSetup(args))
    }
}

@Test(arguments: [true, false]) @MainActor
func awsSSOImportedExpiredSessionRenewsOnFirstUse(validRegistration: Bool) async throws {
    let profile = try #require(AWSProfileChain.parse(ssoConfig, selectedProfile: "work").sso)
    let f = SSOFixture()
    let registrationYear = validRegistration ? "2040" : "2020"
    let fixture = """
    {"startUrl":"https://example.awsapps.com/start","region":"us-east-1","accessToken":"expired",
     "expiresAt":"2020-01-01T12:00:00UTC","refreshToken":"example","clientId":"client",
     "clientSecret":"example","registrationExpiresAt":"\(registrationYear)-01-01T12:00:00Z"}
    """
    let imported = try AWSSessionImport.validated(Data(fixture.utf8), for: profile)
    f.storage[profile.sessionKey] = try JSONEncoder().encode(imported)
    #expect(f.paths.isEmpty && f.opened == 0)
    _ = try await f.provider.credentials(profile, validate: {})
    #expect(f.opened == (validRegistration ? 0 : 1))
    #expect(f.paths.first == (validRegistration ? "/token" : "/client/register"))
}

@Test func awsSSOImportChecksAuthorityExpiryAndCleanup() throws {
    let profile = try #require(AWSProfileChain.parse(ssoConfig, selectedProfile: "work").sso)
    let fixture = """
    {"startUrl":"https://example.awsapps.com/start","region":"us-east-1","accessToken":"fixture",
     "expiresAt":"2020-01-01T12:00:00UTC","refreshToken":"example","clientId":"client",
     "clientSecret":"example","registrationExpiresAt":"2030-01-01T12:00:00Z"}
    """
    for (field, invalid) in [("example.awsapps.com", "other.awsapps.com"), ("us-east-1", "eu-west-1"),
                              ("2020", "invalid"), ("2030", "invalid"), ("clientId", "missing")] {
        let data = Data(fixture.replacingOccurrences(of: field, with: invalid).utf8)
        #expect(throws: AuthorizationFailure.self) { try AWSSessionImport.validated(data, for: profile) }
    }
    // O_NOFOLLOW_ANY rejects the /var symlink in the default temporary directory.
    let directory = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent(AWSSessionImport.filename(for: profile))
    let unrelated = directory.appendingPathComponent("wrong.json")
    try fixture.write(to: unrelated, atomically: true, encoding: .utf8)
    func unavailable() throws -> Bool? {
        try AWSSessionImport.migrate(directory: directory, profile: profile,
            insert: { _, _ in Issue.record("Unexpected import") }, read: { _ in nil },
            confirmCleanup: { Issue.record("Unexpected cleanup"); return false })
    }
    #expect(try unavailable() == nil)
    try FileManager.default.createSymbolicLink(at: url, withDestinationURL: unrelated)
    #expect(throws: (any Error).self) { try unavailable() }
    try FileManager.default.removeItem(at: url)
    #expect(try String(contentsOf: unrelated, encoding: .utf8) == fixture)
    try fixture.write(to: url, atomically: true, encoding: .utf8)
    var saved: Data?
    func migrate(_ cleanup: () -> Bool) throws -> Bool {
        let result = try AWSSessionImport.migrate(directory: directory, profile: profile, insert: { data, key in
            #expect(key == profile.sessionKey)
            if saved == nil { saved = data }
        }, read: { _ in saved }, confirmCleanup: cleanup)
        return try #require(result)
    }
    #expect(try !migrate { false })
    #expect(try String(contentsOf: url, encoding: .utf8) == fixture)
    let original = try #require(saved)
    saved = Data("{}".utf8)
    #expect(throws: (any Error).self) { try migrate { Issue.record("Unverified copy"); return true } }
    saved = original
    #expect(throws: AuthorizationFailure.self) {
        try migrate {
            try? "changed".write(to: url, atomically: true, encoding: .utf8)
            return true
        }
    }
    #expect(try String(contentsOf: url, encoding: .utf8) == "changed")
    try fixture.write(to: url, atomically: true, encoding: .utf8)
    #expect(try migrate { true })
    #expect(!FileManager.default.fileExists(atPath: url.path))
}

@Test func awsSSOCleanupProtectsSharedOrChangedRegistrations() throws {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let profile = try #require(AWSProfileChain.parse(ssoConfig, selectedProfile: "work").sso)
    let protected = try JSONEncoder().encode(AWSSSOSession(accessToken: "fixture", refreshToken: nil, expiration: Date(),
        clientId: "client", clientSecret: "fixture", clientSecretExpiresAt: Date()))
    let registration = root.appendingPathComponent("registration.json")
    let other = root.appendingPathComponent("other.json")
    let original = #"{"clientId":"client","clientSecret":"fixture","expiresAt":"2030"}"#
    try original.write(to: registration, atomically: true, encoding: .utf8)
    func audit(_ confirm: () -> Bool) -> String? {
        AWSSessionImport.auditCache(directory: root, profile: profile, read: { _ in protected }, confirmRegistration: confirm)
    }
    #expect(audit { false } != nil)
    try #"{"clientId":"client","accessToken":"other"}"#.write(to: other, atomically: true, encoding: .utf8)
    #expect(audit { Issue.record("Shared registration"); return true } != nil)
    try FileManager.default.removeItem(at: other)
    #expect(audit {
        try? "changed".write(to: registration, atomically: true, encoding: .utf8)
        return true
    } != nil)
    #expect(try String(contentsOf: registration, encoding: .utf8) == "changed")
    try original.write(to: registration, atomically: true, encoding: .utf8)
    #expect(audit { true } == nil)
    #expect(!FileManager.default.fileExists(atPath: registration.path))
}
