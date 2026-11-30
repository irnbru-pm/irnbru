import Foundation

public struct FlyContext: Decodable, Sendable {
    public static let loginLabel = "Fly.io login"

    // Only the previous Isotope supplied an app. Retain removal of those entries.
    public let app: String?
    public let command: String?
    public var key: String {
        app.map { "FLY_APP_" + $0.uppercased().replacingOccurrences(of: "-", with: "_") } ?? "FLY_ACCESS_TOKEN"
    }

    public static func app(forKey key: String) -> String? {
        if key == "FLY_ACCESS_TOKEN" { return loginLabel }
        guard key.hasPrefix("FLY_APP_") else { return nil }
        let name = key.dropFirst(8).lowercased().replacingOccurrences(of: "_", with: "-")
        return valid(name) && FlyContext(app: name, command: nil).key == key ? name : nil
    }

    private static func valid(_ app: String) -> Bool {
        app.wholeMatch(of: /[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?/) != nil
    }

    public func validate(_ operation: CredentialOperation, arguments: [String]) throws {
        if let app {
            guard Self.valid(app), operation == .delete,
                  ["-a", "--app"].contains(where: { arguments == ["auth", "forget", $0, app] }) else {
                throw AuthorizationFailure("Invalid legacy Fly app credential operation.")
            }
        } else if operation == .delete && command != "flyctl auth logout" {
            throw AuthorizationFailure("Fly credential removal requires logout.")
        }
    }

    public func classify(_ args: [String]) -> SecretGateRequestClassification {
        var words = args
        if words.count >= 3, ["-a", "--app"].contains(words[words.count - 2]), let app = words.last, Self.valid(app) {
            words.removeLast(2)
        }
        let level = CloudCommandPolicy.fly.classify(words)
        if level == .mutating || level == .secretDump {
            guard let command, command.hasPrefix("flyctl "),
                  words.starts(with: command.dropFirst("flyctl ".count).split(separator: " ").map(String.init)),
                  command.count > "flyctl ".count else { return .unknown }
        }
        return level
    }

    public static func validateToken(_ value: String) throws {
        guard !value.isEmpty, value.utf8.count <= 65536,
              value.utf8.allSatisfy({ (32...126).contains($0) }) else { throw AuthorizationFailure("Invalid flyctl session.") }
    }
}
