import Foundation

public struct GcloudContext: Decodable {
    public let account: String
    public let project: String?
    public let billing_project: String?
    let universe: String

    public func validate(key: String) throws {
        guard universe == "googleapis.com", !account.isEmpty, account.utf8.count <= 240,
              [account, project, billing_project].compactMap({ $0 }).allSatisfy({
                  $0.utf8.count <= 240 && $0.rangeOfCharacter(from: .controlCharacters) == nil
              }), key == Self.key(for: account) else {
            throw AuthorizationFailure("Invalid gcloud account or destination.")
        }
    }

    static func key(for account: String) -> String {
        "GCLOUD_AUTH_" + account.utf8.map { String(format: "%02X", $0) }.joined()
    }

    public static func account(forKey key: String) -> String? {
        let prefix = "GCLOUD_AUTH_"
        guard key.hasPrefix(prefix) else { return nil }
        var hex = key.dropFirst(prefix.count)
        var bytes = Data()
        guard !hex.isEmpty, hex.count <= 480, hex.count.isMultiple(of: 2) else { return nil }
        while !hex.isEmpty {
            guard let byte = UInt8(hex.prefix(2), radix: 16) else { return nil }
            bytes.append(byte)
            hex = hex.dropFirst(2)
        }
        return String(data: bytes, encoding: .utf8)
    }

    public static func classification(_ arguments: [String]) -> SecretGateRequestClassification {
        switch arguments {
        case ["projects", "list"], ["compute", "instances", "list"], ["storage", "buckets", "list"]:
            .readOnly
        case ["auth", "revoke"]:
            .mutating
        default:
            .unknown
        }
    }

    public static func validateCredential(_ value: String) throws {
        let allowed: Set<String> = ["type", "client_id", "client_secret", "refresh_token", "revoke_uri", "scopes", "token_uri", "rapt_token", "universe_domain"]
        guard value.utf8.count <= 65536, let fields = try JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any],
              Set(fields.keys).isSubset(of: allowed), fields["type"] as? String == "authorized_user",
              fields["universe_domain"] as? String == "googleapis.com",
              fields["revoke_uri"] as? String == "https://oauth2.googleapis.com/revoke",
              ["https://oauth2.googleapis.com/token", "https://accounts.google.com/o/oauth2/token"].contains(fields["token_uri"] as? String ?? ""),
              ["client_id", "client_secret", "refresh_token"].allSatisfy({ key in
                  guard let s = fields[key] as? String else { return false }
                  return !s.isEmpty && !s.contains("\0")
              }) else { throw AuthorizationFailure("Unsupported Google OAuth credential.") }
    }
}
