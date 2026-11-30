import Foundation

struct GitHubAccount: Hashable {
    let host: String
    let login: String?
}

/// Presentation metadata. Both underlying slots retain their own authorization and history.
public struct GitHubAccountRow: Codable, Sendable {
    public let key: String
    public private(set) var title: String
    public private(set) var defaultHost: String?
    private var alias: String?
    public var credentialKeys: [String] { [key] + (alias.map { [$0] } ?? []) }

    public init(key: String) {
        self.key = key
        title = key
    }

    public static func inventory(keys: [String], read: (String) -> String?) -> [Self] {
        inventory(keys: keys, accounts: HomebrewCredentialMigration.githubAccounts(), read: read)
    }

    static func inventory(keys: [String], accounts: [String: Set<GitHubAccount>], read: (String) -> String?) -> [Self] {
        var rows: [String: Self] = [:]
        for key in keys {
            var row = Self(key: key)
            if let labels = accounts[key], labels.count == 1, let account = labels.first {
                if let login = account.login {
                    row.title = "@\(login) · \(account.host)"
                } else {
                    row.title = "\(account.host) (host default)"
                    row.defaultHost = account.host
                }
            }
            rows[key] = row
        }

        for key in keys {
            guard let labels = accounts[key], labels.count == 1, let identity = labels.first, identity.login == nil else { continue }
            let host = identity.host
            let candidates = keys.filter { $0.hasPrefix(key + "_") }
            guard !candidates.isEmpty, let token = read(key), !token.isEmpty else { continue }
            var matches: [String] = []
            var resolved = true
            for candidate in candidates {
                let labels = accounts[candidate] ?? []
                if !labels.isEmpty && labels.allSatisfy({ $0.host != host }) { continue }
                guard let value = read(candidate) else { resolved = false; break }
                if token.utf8.elementsEqual(value.utf8) { matches.append(candidate) }
            }
            guard resolved, matches.count == 1, let match = matches.first,
                  let labels = accounts[match], labels.count == 1, let account = labels.first,
                  account.host == host, let login = account.login else { continue }
            rows[match]?.title = "@" + login
            rows[match]?.defaultHost = host
            rows[match]?.alias = key
            rows.removeValue(forKey: key)
        }
        return keys.compactMap { rows[$0] }
    }
}
