import CryptoKit
import Foundation
import Testing
@testable import IrnBruAuthorization

@Test @MainActor func consoleLoginExchangesAndRefreshesInHelperCustody() async throws {
    var records: [String: Data] = [:]
    var requests = 0
    var challenge = ""
    var publicKey: P256.Signing.PublicKey?
    func decode(_ text: String) throws -> Data {
        let base = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return try #require(Data(base64Encoded: base + String(repeating: "=", count: (4 - base.count % 4) % 4)))
    }
    let identity = "arn:aws:iam::123456789012:user/test"
    let provider = AWSConsoleLogin(read: { records[$0] }, write: { records[$0] = $1 }, names: { Array(records.keys) }) { request in
        requests += 1
        #expect(request.url?.absoluteString == "https://us-east-2.signin.aws.amazon.com/v1/token")
        let body = try JSONDecoder().decode([String: String].self, from: #require(request.httpBody))
        #expect(body["clientId"] == "arn:aws:signin:::devtools/cross-device")
        let jwt = try #require(request.value(forHTTPHeaderField: "DPoP")).components(separatedBy: ".")
        let header = try #require(JSONSerialization.jsonObject(with: decode(jwt[0])) as? [String: Any])
        let jwk = try #require(header["jwk"] as? [String: String])
        let key = try P256.Signing.PublicKey(x963Representation: Data([4]) + decode(#require(jwk["x"])) + decode(#require(jwk["y"])))
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: decode(jwt[2]))
        #expect(key.isValidSignature(signature, for: Data(jwt.prefix(2).joined(separator: ".").utf8)))
        if requests == 1 {
            #expect(body["grantType"] == "authorization_code")
            #expect(body["code"] == "test-code")
            let verifier = try #require(body["codeVerifier"])
            #expect(try decode(challenge) == Data(SHA256.hash(data: Data(verifier.utf8))))
            publicKey = key
        } else {
            #expect(key.rawRepresentation == publicKey?.rawRepresentation)
            #expect(body["grantType"] == "refresh_token")
            #expect(body["refreshToken"] == "refresh-1")
        }
        let payload = try JSONEncoder().encode(["sub": identity]).base64EncodedString()
        return try JSONSerialization.data(withJSONObject: ["tokenType": requests == 1 ? "Bearer" : "aws_sigv4", "expiresIn": requests == 1 ? 60 : 3600, "refreshToken": "refresh-\(requests)",
            "accessToken": ["accessKeyId": "ASIA", "secretAccessKey": "test", "sessionToken": "temporary-\(requests)"], "idToken": "header.\(payload).signature"])
    }
    let subject = try await provider.login(name: "work", region: "us-east-2", expectedIdentity: nil, validate: {}) { url in
        let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        challenge = try #require(query.first { $0.name == "code_challenge" }?.value)
        let state = try #require(query.first { $0.name == "state" }?.value)
        let expectedURL = "https://us-east-2.signin.aws.amazon.com/v1/authorize?response_type=code"
            + "&client_id=arn%3Aaws%3Asignin%3A%3A%3Adevtools%2Fcross-device&state=\(state.lowercased())"
            + "&code_challenge_method=SHA-256&scope=openid"
            + "&redirect_uri=https%3A%2F%2Fus-east-2.signin.aws.amazon.com%2Fv1%2Fsessions%2Fconfirmation"
            + "&code_challenge=\(challenge)"
        #expect(url.absoluteString == expectedURL)
        return Data("code=test-code&state=\(state)".utf8).base64EncodedString()
    }
    #expect(subject == identity)
    let revision = try #require(try provider.revision("work"))
    for _ in 0..<2 {
        let credentials = try await provider.credentials("work", expectedIdentity: identity, verify: { _ in throw AuthorizationFailure("unexpected browser sign-in") }, validate: {})
        #expect(credentials.sessionToken == "temporary-2")
        let remaining = try #require(credentials.expiration).timeIntervalSinceNow
        #expect((300...900).contains(remaining))
        #expect(try provider.revision("work") == revision)
    }
    #expect(requests == 2)
    #expect(try provider.profiles() == ["work"])
    try provider.logout("work")
    #expect(try provider.profiles().isEmpty)
    await #expect(throws: AuthorizationFailure.self) { try await provider.credentials("work", expectedIdentity: nil, verify: { _ in throw AuthorizationFailure("unexpected browser sign-in") }, validate: {}) }
}

@Test @MainActor func consoleLoginBindsCommandProfileAndBrowserState() throws {
    #expect(try AWSInvocation.consoleAction(["--profile", "work", "login", "--region=us-east-2"])?.region == "us-east-2")
    #expect(try AWSInvocation.consoleAction(["logout", "--profile=work"])?.name == "logout")
    #expect(try AWSInvocation.consoleAction(["sso", "login"]) == nil)
    #expect(try AWSInvocation.consoleAction(["login", "help"]) == nil)
    #expect(throws: AWSCredentialError.self) { try AWSInvocation.consoleAction(["login", "--endpoint-url", "https://example.org"]) }
    #expect(throws: AuthorizationFailure.self) { try AWSConsoleLogin.code(Data("state=other&code=abc".utf8).base64EncodedString(), state: "expected") }
    #expect(throws: AWSCredentialError.self) { try AWSConsoleLogin.endpoint("example.org/") }
    #expect(throws: AWSCredentialError.self) { try AWSProfileChain.parse("", selectedProfile: "work", storedProfiles: ["work"], consoleProfiles: ["work"]) }
    let config = "[profile work]\nlogin_session=arn:aws:iam::123456789012:user/test\n[profile prod]\nsource_profile=work\nrole_arn=production"
    let chain = try AWSProfileChain.parse(config, selectedProfile: "prod", consoleProfiles: ["work"])
    #expect(chain.consoleLogin)
    #expect(chain.profiles.first?.loginIdentity == "arn:aws:iam::123456789012:user/test")
    let rows = try AWSProfiles(config: config, credentials: "").rows(stored: [], consoleProfiles: ["work"])
    #expect(rows.first { $0.name == "work" }?.kind == "Console login")
    #expect(rows.first { $0.name == "prod" }?.status == "Uses protected work")
}

@Test @MainActor func revokedConsoleRefreshCannotRestoreSession() async throws {
    var stored: Data?
    var revoked = false
    let provider = AWSConsoleLogin(read: { _ in stored }, write: { _, value in stored = value }, names: { [] }) { _ in
        stored = nil
        revoked = true
        return Data(#"{"accessToken":{"accessKeyId":"ASIA","secretAccessKey":"test","sessionToken":"temporary"},"refreshToken":"rotated","expiresIn":900,"tokenType":"aws_sigv4"}"#.utf8)
    }
    let expired = AWSCredentials(accessKeyID: "old", secretAccessKey: "test", sessionToken: "expired", expiration: .distantPast)
    let session = AWSConsoleLogin.Session(revision: UUID(), identity: "arn:aws:iam::123456789012:user/test", region: "us-east-1",
                                          key: P256.Signing.PrivateKey().rawRepresentation, refreshToken: "test", credentials: expired)
    stored = try JSONEncoder().encode(session)
    await #expect(throws: AuthorizationFailure.self) {
        try await provider.credentials("work", expectedIdentity: nil, verify: { _ in throw AuthorizationFailure("unexpected browser sign-in") }) {
            if revoked { throw AuthorizationFailure("AWS authority changed during issuance.") }
        }
    }
    #expect(revoked)
    #expect(stored == nil)
}

@Test @MainActor func consoleCredentialsSkipGetSessionTokenAndCanAssumeRoles() async throws {
    let temporary = AWSCredentials(accessKeyID: "ASIA", secretAccessKey: "test", sessionToken: "temporary", expiration: Date().addingTimeInterval(900))
    let config = "[profile prod]\nsource_profile=work\nrole_arn=production"
    for name in ["work", "prod"] {
        let chain = try AWSProfileChain.parse(config, selectedProfile: name, consoleProfiles: ["work"])
        var actions: [String] = []
        _ = try await AWSCredentialIssuer.resolve(temporary, chain: chain, arguments: ["sts", "get-caller-identity"], processID: 1,
            validate: {}, mfa: { _ in throw AuthorizationFailure("unexpected MFA") }, sts: { _, params, base in
                #expect(base == temporary)
                actions.append(try #require(params["Action"]))
                return temporary
            })
        #expect(actions == (name == "work" ? [] : ["AssumeRole"]))
    }
}

@Test(arguments: ["HTTP401", "InvalidGrantException", "HTTP503"])
@MainActor func rejectedConsoleRefreshRenewsTheSameProfile(errorCode: String) async throws {
    let identity = "arn:aws:iam::123456789012:user/test"
    let expired = AWSCredentials(accessKeyID: "old", secretAccessKey: "test", sessionToken: "expired", expiration: .distantPast)
    let session = AWSConsoleLogin.Session(revision: UUID(), identity: identity, region: "us-east-2",
        key: P256.Signing.PrivateKey().rawRepresentation, refreshToken: "expired", credentials: expired)
    var stored: Data? = try JSONEncoder().encode(session)
    let original = stored
    var signedInIdentity = identity + "-other"
    var grants: [String] = []
    let provider = AWSConsoleLogin(read: { _ in stored }, write: { _, value in stored = value }, names: { ["work"] }) { request in
        let fields = try JSONDecoder().decode([String: String].self, from: #require(request.httpBody))
        grants.append(try #require(fields["grantType"]))
        if fields["grantType"] == "refresh_token" { throw AWSSSOServiceError(code: errorCode) }
        let payload = try JSONEncoder().encode(["sub": signedInIdentity]).base64EncodedString()
        return try JSONSerialization.data(withJSONObject: ["idToken": "header.\(payload).signature",
            "accessToken": ["accessKeyId": "ASIA", "secretAccessKey": "test", "sessionToken": "renewed"],
            "refreshToken": "new", "expiresIn": 900, "tokenType": "aws_sigv4"])
    }
    func verify(_ url: URL) throws -> String {
        #expect(url.host == "us-east-2.signin.aws.amazon.com")
        let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        let state = try #require(query.first { $0.name == "state" }?.value)
        return Data("code=test-code&state=\(state)".utf8).base64EncodedString()
    }
    await #expect(throws: AuthorizationFailure.self) {
        try await provider.credentials("work", expectedIdentity: nil, verify: verify, validate: {})
    }
    #expect(stored == original)
    if errorCode == "HTTP503" {
        #expect(grants == ["refresh_token"])
        return
    }
    #expect(grants == ["refresh_token", "authorization_code"])
    grants.removeAll()
    signedInIdentity = identity
    let credentials = try await provider.credentials("work", expectedIdentity: nil, verify: verify, validate: {})
    #expect(credentials.sessionToken == "renewed")
    #expect(grants == ["refresh_token", "authorization_code"])
    #expect(try provider.revision("work") == session.revision)
}
