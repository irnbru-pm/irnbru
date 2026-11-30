import Foundation

/// Protocol v1 uses two case-sensitive path components for each entry.
public struct KeyringEntry: Equatable, Sendable {
    public let service: String
    public let account: String
    public var key: String { service + "/" + account }
    public var grant: String { "keyring/" + key }

    public init?(service: String, account: String) {
        for part in [service, account] {
            guard part.utf8.count <= 120, part.wholeMatch(of: /[A-Za-z0-9_][A-Za-z0-9_@.+-]*/) != nil else { return nil }
        }
        self.service = service
        self.account = account
    }

    public init?(key: String) {
        let parts = key.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        self.init(service: String(parts[0]), account: String(parts[1]))
    }

    public func add(_ value: String) throws {
        guard !value.isEmpty, value.utf8.count <= 64 * 1024, !value.contains("\0") else {
            throw AuthorizationFailure("Enter a nonempty secret of up to 64 KiB.")
        }
        try VaultStore.CredentialService.keyring.store.insertCredential(value, account: key)
    }

    public static func validGrant(_ name: String) -> Bool {
        name.hasPrefix("keyring/") && KeyringEntry(key: String(name.dropFirst(8))) != nil
    }

    public func matches(_ operation: CredentialOperation, arguments: [String]) -> Bool {
        let command: String = switch operation { case .use: "get"; case .save: "set"; case .delete: "del" }
        return arguments == [command, service, account]
    }
}
