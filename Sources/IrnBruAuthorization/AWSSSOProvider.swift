import Foundation

public struct AWSSSOServiceError: Error, LocalizedError, Sendable {
    public let code: String
    var operation: String? = nil
    public var errorDescription: String? {
        let action = operation ?? "request"
        return "IAM Identity Center \(action) failed (\(code))."
    }
}

// The managed session lives behind the helper's Keychain entitlement.
struct AWSSSOSession: Codable, Equatable {
    var accessToken: String
    var refreshToken: String?
    var expiration: Date
    let clientId: String
    let clientSecret: String
    let clientSecretExpiresAt: Date
}

@MainActor public final class AWSSSOProvider {
    public typealias Transport = @MainActor (URLRequest) async throws -> Data
    private let read: (String) throws -> Data?
    private let write: (String, Data?) throws -> Void
    private let transport: Transport
    private let openBrowser: (URL, String) throws -> Void
    private let now: () -> Date
    private let sleep: @MainActor (TimeInterval) async throws -> Void
    private var busy: Set<String> = []
    public private(set) var revision = UUID()

    public init(read: @escaping (String) throws -> Data?, write: @escaping (String, Data?) throws -> Void,
                transport: @escaping Transport = AWSSSOProvider.send,
                openBrowser: @escaping (URL, String) throws -> Void,
                now: @escaping () -> Date = Date.init,
                sleep: @escaping @MainActor (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.read = read; self.write = write; self.transport = transport
        self.openBrowser = openBrowser; self.now = now; self.sleep = sleep
    }

    public func logout(_ profile: AWSSSOProfile) throws {
        // Invalidate in-flight writes and issued credentials even if deletion fails.
        revision = UUID()
        try write(profile.sessionKey, nil)
    }

    public func credentials(_ profile: AWSSSOProfile, forceLogin: Bool = false, whileWaiting: @MainActor () throws -> Void = {}, validate: @escaping @MainActor () async throws -> Void) async throws -> AWSCredentials {
        let expectedRevision = revision
        let check: @MainActor () async throws -> Void = {
            try await validate()
            try Task.checkCancellation()
            guard self.revision == expectedRevision else { throw AuthorizationFailure("SSO session changed; retry the command.") }
        }
        while busy.contains(profile.sessionKey) {
            try await sleep(0.1)
            try Task.checkCancellation()
            try whileWaiting()
            guard revision == expectedRevision else { throw AuthorizationFailure("SSO session changed; retry the command.") }
        }
        // Reserve before suspending for full verification. No session data is read until it succeeds.
        busy.insert(profile.sessionKey)
        defer { busy.remove(profile.sessionKey) }
        try await check()
        let token = try await accessToken(profile, forceLogin: forceLogin, validate: check)
        try await check()
        var url = URLComponents(string: "https://portal.sso.\(profile.region).amazonaws.com/federation/credentials")!
        url.queryItems = [URLQueryItem(name: "account_id", value: profile.accountID), URLQueryItem(name: "role_name", value: profile.roleName)]
        var request = URLRequest(url: url.url!)
        request.setValue(token, forHTTPHeaderField: "x-amz-sso_bearer_token")
        struct Response: Decodable {
            struct Credentials: Decodable { let accessKeyId: String; let secretAccessKey: String; let sessionToken: String; let expiration: Double }
            let roleCredentials: Credentials
        }
        let data: Data
        do { data = try await send(request, operation: "role credential retrieval") }
        catch let error as AWSSSOServiceError where error.code == "UnauthorizedException" {
            try await check()
            try write(profile.sessionKey, nil)
            throw AuthorizationFailure("SSO session was rejected. Retry your command to sign in again.")
        }
        try await check()
        let value = try JSONDecoder().decode(Response.self, from: data).roleCredentials
        let expiration = Date(timeIntervalSince1970: value.expiration / 1000)
        guard !value.accessKeyId.isEmpty, !value.secretAccessKey.isEmpty, !value.sessionToken.isEmpty, expiration > now() else {
            throw AWSCredentialError.invalidResponse("invalid SSO role credentials")
        }
        return AWSCredentials(accessKeyID: value.accessKeyId, secretAccessKey: value.secretAccessKey, sessionToken: value.sessionToken, expiration: expiration)
    }

    private func accessToken(_ profile: AWSSSOProfile, forceLogin: Bool, validate: @MainActor () async throws -> Void) async throws -> String {
        if !forceLogin, let data = try read(profile.sessionKey) {
            guard data.count <= 128 * 1024 else { throw AuthorizationFailure("Oversized SSO session.") }
            var session = try JSONDecoder().decode(AWSSSOSession.self, from: data)
            if session.expiration > now(), session.refreshToken == nil || session.clientSecretExpiresAt <= now() || session.expiration.timeIntervalSince(now()) > 300 { return session.accessToken }
            if let refresh = session.refreshToken, session.clientSecretExpiresAt > now() {
                do {
                    let token: Token = try await post(profile, path: "token", operation: "token refresh", body: ["grantType": "refresh_token", "clientId": session.clientId, "clientSecret": session.clientSecret, "refreshToken": refresh])
                    try await validate()
                    try apply(token, to: &session)
                    try write(profile.sessionKey, JSONEncoder().encode(session))
                    return session.accessToken
                } catch let error as AWSSSOServiceError where [
                    "InvalidGrantException", "InvalidClientException", "UnauthorizedClientException", "ExpiredTokenException",
                    "InvalidRequestException", "UnsupportedGrantTypeException", "HTTP400",
                ].contains(error.code) {
                    try await validate()
                    // A rejected refresh can leave the existing access token usable until expiry.
                    if session.expiration > now() { return session.accessToken }
                    // Keep the existing record until device sign-in successfully replaces it.
                }
            }
        }
        try await validate()
        struct Client: Decodable { let clientId: String; let clientSecret: String; let clientSecretExpiresAt: Double }
        let client: Client = try await post(profile, path: "client/register", operation: "client registration", body: ["clientName": "IrnBru", "clientType": "public", "scopes": ["sso:account:access"], "grantTypes": ["urn:ietf:params:oauth:grant-type:device_code", "refresh_token"]])
        try await validate()
        guard !client.clientId.isEmpty, !client.clientSecret.isEmpty, Date(timeIntervalSince1970: client.clientSecretExpiresAt) > now() else { throw AWSCredentialError.invalidResponse("invalid SSO client registration") }
        struct Device: Decodable { let deviceCode: String; let userCode: String; let verificationUriComplete: String; let expiresIn: Int; let interval: Int? }
        let device: Device = try await post(profile, path: "device_authorization", operation: "device authorization", body: ["clientId": client.clientId, "clientSecret": client.clientSecret, "startUrl": profile.startURL])
        try await validate()
        guard let url = URL(string: device.verificationUriComplete), url.scheme == "https", url.host != nil,
              url.user == nil, url.password == nil, !device.deviceCode.isEmpty, !device.userCode.isEmpty,
              (1...1800).contains(device.expiresIn), (1...60).contains(device.interval ?? 5) else {
            throw AWSCredentialError.invalidResponse("invalid SSO device authorization")
        }
        let deadline = now().addingTimeInterval(TimeInterval(device.expiresIn))
        try openBrowser(url, device.userCode)
        var interval = TimeInterval(device.interval ?? 5)
        while now() < deadline {
            try await sleep(min(interval, max(0, deadline.timeIntervalSince(now()))))
            try await validate()
            guard now() < deadline else { break }
            do {
                let token: Token = try await post(profile, path: "token", operation: "device token exchange", body: ["grantType": "urn:ietf:params:oauth:grant-type:device_code", "clientId": client.clientId, "clientSecret": client.clientSecret, "deviceCode": device.deviceCode])
                try await validate()
                var session = AWSSSOSession(accessToken: "", expiration: now(), clientId: client.clientId, clientSecret: client.clientSecret, clientSecretExpiresAt: Date(timeIntervalSince1970: client.clientSecretExpiresAt))
                try apply(token, to: &session)
                try write(profile.sessionKey, JSONEncoder().encode(session))
                return session.accessToken
            } catch let error as AWSSSOServiceError where error.code == "AuthorizationPendingException" {
                continue
            } catch let error as AWSSSOServiceError where error.code == "SlowDownException" {
                interval += 5
            }
        }
        throw AuthorizationFailure("SSO browser sign-in expired. Retry the command.")
    }
    private struct Token: Decodable { let accessToken: String; let refreshToken: String?; let expiresIn: Int }
    private func apply(_ token: Token, to session: inout AWSSSOSession) throws {
        guard !token.accessToken.isEmpty, !token.accessToken.contains("\r"), !token.accessToken.contains("\n"), (1...86400).contains(token.expiresIn) else {
            throw AWSCredentialError.invalidResponse("invalid SSO token")
        }
        session.accessToken = token.accessToken
        session.refreshToken = token.refreshToken ?? session.refreshToken
        session.expiration = now().addingTimeInterval(TimeInterval(token.expiresIn))
    }
    private func post<T: Decodable>(_ profile: AWSSSOProfile, path: String, operation: String, body: [String: Any]) async throws -> T {
        var request = URLRequest(url: URL(string: "https://oidc.\(profile.region).amazonaws.com/\(path)")!)
        request.httpMethod = "POST"; request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return try JSONDecoder().decode(T.self, from: await send(request, operation: operation))
    }
    private func send(_ request: URLRequest, operation: String) async throws -> Data {
        do { return try await transport(request) }
        catch var error as AWSSSOServiceError {
            error.operation = operation
            throw error
        }
    }
    public static func send(_ input: URLRequest) async throws -> Data {
        var request = input; request.timeoutInterval = 30
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil; configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: NoSSORedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (stream, response) = try await session.bytes(for: request)
        var data = Data()
        for try await byte in stream {
            guard data.count < 1024 * 1024 else { throw AWSCredentialError.invalidResponse("SSO response exceeds 1 MiB") }
            data.append(byte)
        }
        guard let http = response as? HTTPURLResponse else { throw AWSCredentialError.invalidResponse("invalid SSO response") }
        guard (200..<300).contains(http.statusCode) else {
            // Never propagate response bodies, URLs, or tokens to logs or clients.
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let raw = (object?["error"] as? String) ?? (object?["__type"] as? String) ?? http.value(forHTTPHeaderField: "x-amzn-errortype") ?? "HTTP\(http.statusCode)"
            let code = raw.split(separator: "#").last?.split(separator: ":").first.map(String.init) ?? "Unknown"
            let oauth = [
                "authorization_pending": "AuthorizationPendingException", "slow_down": "SlowDownException",
                "invalid_grant": "InvalidGrantException", "invalid_client": "InvalidClientException",
                "unauthorized_client": "UnauthorizedClientException", "expired_token": "ExpiredTokenException",
                "access_denied": "AccessDeniedException", "invalid_request": "InvalidRequestException",
                "invalid_scope": "InvalidScopeException", "unsupported_grant_type": "UnsupportedGrantTypeException",
                "invalid_client_metadata": "InvalidClientMetadataException",
            ]
            let allowed = Set(oauth.values).union(["UnauthorizedException", "ResourceNotFoundException", "TooManyRequestsException"])
            throw AWSSSOServiceError(code: oauth[code] ?? (allowed.contains(code) ? code : "HTTP\(http.statusCode)"))
        }
        return data
    }
}
private final class NoSSORedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
}
