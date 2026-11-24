import Foundation

public struct CloudflareContext: Decodable, Sendable {
    public let profile: String
    public let account: String
    public let zone: String
    public let operation: String
    private static let prefix = "CF_OAUTH_"
    public var key: String { Self.prefix + profile.utf8.map { String(format: "%02X", $0) }.joined() }

    public static func profile(forKey key: String) -> String? {
        guard key.hasPrefix(prefix) else { return nil }
        let hex = Array(key.dropFirst(prefix.count).utf8)
        guard (2...128).contains(hex.count), hex.count.isMultiple(of: 2) else { return nil }
        var bytes = [UInt8]()
        for index in stride(from: 0, to: hex.count, by: 2) {
            guard let byte = UInt8(String(decoding: hex[index...index+1], as: UTF8.self), radix: 16) else { return nil }
            bytes.append(byte)
        }
        return String(bytes: bytes, encoding: .utf8)
    }

    public func validate(arguments: [String]) throws {
        guard profile.wholeMatch(of: /[a-zA-Z0-9_-]{1,64}/) != nil,
              [account, zone].allSatisfy({ $0.isEmpty || $0.wholeMatch(of: /[a-fA-F0-9]{32}/) != nil }),
              operation.utf8.count <= 256, operation.wholeMatch(of: /[a-z0-9-]+( [a-z0-9-]+)*/) != nil,
              arguments.starts(with: operation.components(separatedBy: " ")) else {
            throw AuthorizationFailure("Invalid Cloudflare profile, destination, or command.")
        }
    }

    public static func validateCredential(_ value: String) throws {
        let timestamp = ISO8601DateFormatter()
        timestamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard value.utf8.count <= 65536, let object = try JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any],
              Set(object.keys).isSubset(of: ["oauth_token", "expiration_time", "scopes", "refresh_token"]),
              let token = object["oauth_token"] as? String, !token.isEmpty,
              let expiry = object["expiration_time"] as? String, timestamp.date(from: expiry) != nil,
              let scopes = object["scopes"] as? [String], scopes.count <= 512,
              object["refresh_token"] == nil || object["refresh_token"] is String else { throw AuthorizationFailure("Invalid Cloudflare OAuth record.") }
    }
}
