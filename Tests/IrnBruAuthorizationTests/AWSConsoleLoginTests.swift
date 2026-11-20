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
        return try JSONSerialization.data(withJSONObject: ["expiresIn": requests == 1 ? 60 : 900, "refreshToken": "refresh-\(requests)",
            "accessToken": ["accessKeyId": "ASIA", "secretAccessKey": "test", "sessionToken": "temporary-\(requests)"], "idToken": "header.\(payload).signature"])
    }
    let subject = try await provider.login(name: "work", region: "us-east-2", expectedIdentity: nil, validate: {}) { url in
        let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        challenge = try #require(query.first { $0.name == "code_challenge" }?.value)
        let state = try #require(query.first { $0.name == "state" }?.value)
        return Data("code=test-code&state=\(state)".utf8).base64EncodedString()
    }
    #expect(subject == identity)
    let revision = try #require(try provider.revision("work"))
    for _ in 0..<2 {
        let credentials = try await provider.credentials("work", expectedIdentity: identity, validate: {})
        #expect(credentials.sessionToken == "temporary-2")
        #expect(try provider.revision("work") == revision)
    }
    #expect(requests == 2)
    #expect(try provider.profiles() == ["work"])
    try provider.logout("work")
    #expect(try provider.profiles().isEmpty)
    await #expect(throws: AuthorizationFailure.self) { try await provider.credentials("work", expectedIdentity: nil, validate: {}) }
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
