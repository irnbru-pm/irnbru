import Foundation

public struct FlyContext: Decodable, Sendable {
    public let app: String
    public var key: String { "FLY_APP_" + app.uppercased().replacingOccurrences(of: "-", with: "_") }

    public static func app(forKey key: String) -> String? {
        guard key.hasPrefix("FLY_APP_") else { return nil }
        let name = key.dropFirst(8).lowercased().replacingOccurrences(of: "_", with: "-")
        return valid(name) && FlyContext(app: name).key == key ? name : nil
    }

    private static func valid(_ app: String) -> Bool {
        app.wholeMatch(of: /[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?/) != nil
    }

    public func validate(_ operation: CredentialOperation, arguments: [String]) throws {
        let command = switch operation {
        case .use: ["status"]
        case .save: ["auth", "import"]
        case .delete: ["auth", "forget"]
        }
        guard Self.valid(app), ["-a", "--app"].contains(where: { arguments == command + [$0, app] }) else {
            throw AuthorizationFailure("The Fly command or selected app changed.")
        }
    }

    public static func validateToken(_ value: String) throws {
        guard value.utf8.count <= 65536, value.hasPrefix("FlyV1 "),
              value.dropFirst(6).split(separator: ",", omittingEmptySubsequences: false).allSatisfy({
                  $0.wholeMatch(of: /(fm2|fm1r|fm1a)_[A-Za-z0-9+\/]+=*/ ) != nil
              }) else { throw AuthorizationFailure("Invalid Fly permission token.") }
    }
}
