import Foundation

package struct GitHubAccount: Hashable, Sendable {
    package let host: String
    package let login: String?
    package init(host: String, login: String?) { self.host = host; self.login = login }
}

/// A unique host-default match shares the account’s standing rules. Each slot retains its own revision and history.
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
        inventory(keys: keys, accounts: GitHubAccount.githubAccounts(), read: read)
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

extension GitHubAccount {
    static func labels(_ source: String) throws -> [String: Set<GitHubAccount>] {
        var accounts: [String: Set<GitHubAccount>] = [:]
        var parents: [(indent: Int, key: String)] = []
        for line in source.components(separatedBy: "\n") {
            let field = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if field.isEmpty || field.hasPrefix("#") { continue }
            guard !line.contains("\t"), let colon = field.firstIndex(of: ":") else {
                throw AuthorizationFailure("Unsupported GitHub CLI hosts file. Review the account configuration before continuing.")
            }
            let indent = line.prefix { $0 == " " }.count
            while let last = parents.last, last.indent >= indent { parents.removeLast() }
            let key = String(field[..<colon])
            let value = field[field.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if parents.isEmpty {
                guard value.isEmpty, key.range(of: #"^[A-Za-z0-9.-]+$"#, options: .regularExpression) != nil else {
                    throw AuthorizationFailure("Unsupported GitHub CLI host entry.")
                }
                accounts[githubKey(service: key, account: ""), default: []].insert(.init(host: key, login: nil))
            } else if let host = parents.first?.key {
                let path = parents.map(\.key)
                let login = path == [host, "users"] ? key : (path == [host] && key == "user" ? value : "")
                if login.wholeMatch(of: /[a-zA-Z0-9_-]{1,100}/) != nil {
                    // gh stores refreshable credentials only in the per-user gh:_refreshable:<host> service.
                    for service in [host, "_refreshable:" + host] {
                        accounts[githubKey(service: service, account: login), default: []].insert(.init(host: host, login: login))
                    }
                }
            }
            if value.isEmpty { parents.append((indent, key)) }
        }
        return accounts
    }

    package static func githubKey(service: String, account: String) -> String {
        func part(_ text: String) -> String {
            text.uppercased().split { !$0.isASCII || !($0.isLetter || $0.isNumber) }.joined(separator: "_")
        }
        return "GH_TOKEN_" + part(service) + (account.isEmpty ? "" : "_" + part(account))
    }

    package static func githubAccounts() -> [String: Set<GitHubAccount>] {
        let env = ProcessInfo.processInfo.environment
        let directory = env["GH_CONFIG_DIR"] ?? ((env["XDG_CONFIG_HOME"] ?? NSHomeDirectory() + "/.config") + "/gh")
        guard let contents = try? AWSProfiles.read(directory + "/hosts.yml") else { return [:] }
        return (try? labels(contents)) ?? [:]
    }
}
