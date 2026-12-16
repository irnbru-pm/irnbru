import CryptoKit
import Foundation

@MainActor public final class AWSConsoleLogin {
    struct Session: Codable {
        let revision: UUID
        let identity: String
        let region: String
        let key: Data
        let refreshToken: String
        let credentials: AWSCredentials
    }
    private static let client = "arn:aws:signin:::devtools/cross-device"
    private let read: (String) throws -> Data?
    private let write: (String, Data?) throws -> Void
    private let names: () throws -> [String]
    private var busy: Set<String> = []
    private let transport: AWSSSOProvider.Transport

    public convenience init() {
        let store = VaultStore.CredentialService.awsLogin.store
        self.init(read: store.read, write: { name, data in
            if let data { try store.write(data, account: name) } else { try store.delete(name) }
        }, names: store.names, transport: AWSSSOProvider.send)
    }
    init(read: @escaping (String) throws -> Data?, write: @escaping (String, Data?) throws -> Void,
         names: @escaping () throws -> [String], transport: @escaping AWSSSOProvider.Transport) {
        self.read = read
        self.write = write
        self.names = names
        self.transport = transport
    }
    public func profiles() throws -> Set<String> { Set(try names()) }
    private func session(_ name: String) throws -> Session? {
        try read(name).map { try JSONDecoder().decode(Session.self, from: $0) }
    }
    public func revision(_ name: String) throws -> UUID? { try session(name)?.revision }
    public func logout(_ name: String) throws { try write(name, nil) }

    static func endpoint(_ region: String) throws -> URL {
        guard region.utf8.count <= 64, region.wholeMatch(of: /[a-z]{2}(-[a-z]+)+-[0-9]+/) != nil,
              !region.hasPrefix("us-iso"), !region.hasPrefix("eu-isoe") else { throw AWSCredentialError.invalidConfig("unsupported AWS sign-in region") }
        let domain = region.hasPrefix("cn-") ? "signin.amazonaws.cn" : region.hasPrefix("us-gov-") ? "signin.amazonaws-us-gov.com" : "signin.aws.amazon.com"
        return URL(string: "https://\(region).\(domain)")!
    }
    private static func encoded(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    static func proof(_ key: P256.Signing.PrivateKey, url: URL) throws -> String {
        let point = key.publicKey.x963Representation.dropFirst()
        let header: [String: Any] = ["typ": "dpop+jwt", "alg": "ES256", "jwk": ["kty": "EC", "crv": "P-256", "x": encoded(point.prefix(32)), "y": encoded(point.suffix(32))]]
        let claims: [String: Any] = ["htm": "POST", "htu": url.absoluteString, "iat": Int(Date().timeIntervalSince1970), "jti": UUID().uuidString]
        let input = try [header, claims].map { encoded(try JSONSerialization.data(withJSONObject: $0)) }.joined(separator: ".")
        return input + "." + encoded(try key.signature(for: Data(input.utf8)).rawRepresentation)
    }
    static func code(_ verification: String, state: String) throws -> String {
        guard verification.utf8.count <= 16384, let data = Data(base64Encoded: verification.trimmingCharacters(in: .whitespacesAndNewlines)),
              let query = String(data: data, encoding: .utf8), let items = URLComponents(string: "?" + query)?.queryItems,
              items.filter({ $0.name == "state" }).map(\.value) == [state],
              items.filter({ $0.name == "code" }).count == 1, let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
            throw AuthorizationFailure("The browser verification code does not match this AWS sign-in.")
        }
        return code
    }
    struct Response: Decodable {
        struct Access: Decodable { let accessKeyId, secretAccessKey, sessionToken: String }
        let accessToken: Access
        let tokenType: String
        let expiresIn: Int
        let refreshToken: String
        let idToken: String?
        func credentials() throws -> AWSCredentials {
            // The structured access token supplies the three credentials used for SigV4.
            guard !tokenType.isEmpty else { throw AWSCredentialError.invalidResponse("empty sign-in tokenType") }
            guard expiresIn > 0 else { throw AWSCredentialError.invalidResponse("expired sign-in credentials") }
            guard !refreshToken.isEmpty else { throw AWSCredentialError.invalidResponse("empty sign-in refreshToken") }
            guard !accessToken.accessKeyId.isEmpty else { throw AWSCredentialError.invalidResponse("empty sign-in accessKeyId") }
            guard !accessToken.secretAccessKey.isEmpty else { throw AWSCredentialError.invalidResponse("empty sign-in secretAccessKey") }
            guard !accessToken.sessionToken.isEmpty else { throw AWSCredentialError.invalidResponse("empty sign-in sessionToken") }
            let expiration = Date().addingTimeInterval(Double(min(expiresIn, 900)))
            return AWSCredentials(accessKeyID: accessToken.accessKeyId, secretAccessKey: accessToken.secretAccessKey, sessionToken: accessToken.sessionToken, expiration: expiration)
        }
        func identity() throws -> String {
            let parts = idToken?.components(separatedBy: ".") ?? []
            if parts.count == 3 {
                var payload = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
                payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
                if let data = Data(base64Encoded: payload), let claims = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let sub = claims["sub"] as? String, sub.hasPrefix("arn:"), sub.utf8.count <= 2048 { return sub }
            }
            throw AWSCredentialError.invalidResponse("missing AWS sign-in identity")
        }
    }
    private func exchange(region: String, key: P256.Signing.PrivateKey, fields: [String: String]) async throws -> Response {
        let url = try Self.endpoint(region).appending(path: "v1/token")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(try Self.proof(key, url: url), forHTTPHeaderField: "DPoP")
        var body = fields
        body["clientId"] = Self.client
        request.httpBody = try JSONEncoder().encode(body)
        return try await JSONDecoder().decode(Response.self, from: transport(request))
    }
    public func login(name: String, region: String, expectedIdentity: String?, validate: @MainActor () async throws -> Void,
                      verify: (URL) throws -> String) async throws -> String {
        guard busy.insert(name).inserted else { throw AuthorizationFailure("AWS sign-in already in progress for this profile.") }
        defer { busy.remove(name) }
        try await validate()
        let previous = try session(name)
        let next = try await browserSession(region: region, revision: UUID(), expectedIdentity: expectedIdentity,
                                            previousIdentity: previous?.identity, validate: validate, verify: verify)
        try await validate()
        try write(name, JSONEncoder().encode(next))
        return next.identity
    }

    private func browserSession(region: String, revision: UUID, expectedIdentity: String?, previousIdentity: String?,
                                validate: @MainActor () async throws -> Void, verify: (URL) throws -> String) async throws -> Session {
        try await validate()
        let base = try Self.endpoint(region)
        let redirect = base.appending(path: "v1/sessions/confirmation").absoluteString
        let state = UUID().uuidString.lowercased()
        let verifier = SymmetricKey(size: .bits256).withUnsafeBytes { Self.encoded(Data($0)) }
        var url = URLComponents(url: base.appending(path: "v1/authorize"), resolvingAgainstBaseURL: false)!
        // Match the AWS CLI's RFC 3986 encoding for nested URLs and ARNs.
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let challenge = Self.encoded(Data(SHA256.hash(data: Data(verifier.utf8))))
        let fields = [("response_type", "code"), ("client_id", Self.client), ("state", state),
                      ("code_challenge_method", "SHA-256"), ("scope", "openid"),
                      ("redirect_uri", redirect), ("code_challenge", challenge)]
        url.percentEncodedQueryItems = fields.map { name, value in
            URLQueryItem(name: name, value: value.addingPercentEncoding(withAllowedCharacters: unreserved)!)
        }
        let code = try Self.code(verify(url.url!), state: state)
        try await validate()
        let key = P256.Signing.PrivateKey()
        let response = try await exchange(region: region, key: key, fields: ["grantType": "authorization_code", "redirectUri": redirect, "code": code, "codeVerifier": verifier])
        let identity = try response.identity()
        guard expectedIdentity.map({ $0 == identity }) ?? true, previousIdentity.map({ $0 == identity }) ?? true else {
            throw AuthorizationFailure("Signed-in AWS identity differs from this profile. Use a separate profile for this identity.")
        }
        return try Session(revision: revision, identity: identity, region: region, key: key.rawRepresentation, refreshToken: response.refreshToken, credentials: response.credentials())
    }
    public func credentials(_ name: String, expectedIdentity: String?, verify: (URL) throws -> String, whileWaiting: @MainActor () throws -> Void = {}, validate: @MainActor () async throws -> Void) async throws -> AWSCredentials {
        while busy.contains(name) {
            try await Task.sleep(for: .milliseconds(100))
            try whileWaiting()
        }
        busy.insert(name)
        defer { busy.remove(name) }
        try await validate()
        guard let session = try session(name), expectedIdentity.map({ $0 == session.identity }) ?? true else { throw AuthorizationFailure("Run aws login for this profile.") }
        if let expiry = session.credentials.expiration, expiry.timeIntervalSinceNow > 300 { return session.credentials }
        let key = try P256.Signing.PrivateKey(rawRepresentation: session.key)
        let next: Session
        do {
            let response = try await exchange(region: session.region, key: key, fields: ["grantType": "refresh_token", "refreshToken": session.refreshToken])
            next = try Session(revision: session.revision, identity: session.identity, region: session.region, key: session.key,
                               refreshToken: response.refreshToken, credentials: response.credentials())
        } catch let error as AWSSSOServiceError where ["HTTP401", "InvalidGrantException", "ExpiredTokenException", "UnauthorizedException"].contains(error.code) {
            // This command's approval is bound to the stored identity and revision.
            next = try await browserSession(region: session.region, revision: session.revision, expectedIdentity: expectedIdentity,
                                            previousIdentity: session.identity, validate: validate, verify: verify)
        } catch let error as AWSSSOServiceError {
            throw AuthorizationFailure("AWS sign-in refresh failed (\(error.code)). Run aws login again for this profile.")
        }
        try await validate()
        try write(name, JSONEncoder().encode(next))
        return next.credentials
    }
}
