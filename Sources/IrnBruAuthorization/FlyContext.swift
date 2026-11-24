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
        if let command {
            if command == "flyctl auth token" || command.hasPrefix("flyctl tokens ") && command != "flyctl tokens list" {
                return .secretDump
            }
            if args == ["deploy"], command == "flyctl deploy" { return .mutating }
        }
        if args == ["auth", "whoami"] || args == ["apps", "list"] || args == ["orgs", "list"] { return .readOnly }
        if args.count == 3, args[0] == "status", ["-a", "--app"].contains(args[1]), Self.valid(args[2]) { return .readOnly }
        return .unknown
    }

    public static func validateToken(_ value: String) throws {
        guard !value.isEmpty, value.utf8.count <= 65536,
              value.utf8.allSatisfy({ (32...126).contains($0) }) else { throw AuthorizationFailure("Invalid flyctl session.") }
    }
}
