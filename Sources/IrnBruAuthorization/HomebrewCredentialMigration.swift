import Foundation
import Security

public enum HomebrewCredentialMigration {
    public static func available(_ tool: String) throws -> Bool {
        switch tool {
        case "awscli": return try AWSProfiles.load().rows(stored: []).contains { $0.importDigest != nil }
        case "gcloud": return try hasGoogleUser()
        case "gh":
            let file = try githubFile(AWSProfiles.read(githubPath))
            if !file.tokens.isEmpty { return true }
            for host in file.hosts.union(["github.com"]) {
                for service in [host, "_refreshable:" + host] {
                    let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                                kSecAttrService as String: "gh:" + service,
                                                kSecReturnAttributes as String: true]
                    let status = SecItemCopyMatching(query as CFDictionary, nil)
                    if status == errSecSuccess { return true }
                    guard status == errSecItemNotFound else { throw AuthorizationFailure("Could not check GitHub CLI account status.") }
                }
            }
            return false
        default: throw AuthorizationFailure("Direct account import is unavailable for this tool.")
        }
    }

    private static var githubPath: String {
        let env = ProcessInfo.processInfo.environment
        return (env["GH_CONFIG_DIR"] ?? ((env["XDG_CONFIG_HOME"] ?? NSHomeDirectory() + "/.config") + "/gh")) + "/hosts.yml"
    }

    public static func moveAWS(confirmCleanup: () -> Bool) throws {
        try moveAWS(directory: NSHomeDirectory() + "/.aws", confirmCleanup: confirmCleanup, save: VaultStore().insertCredential)
    }

    static func moveAWS(directory: String, confirmCleanup: () -> Bool, save: (String, String) throws -> Void) throws {
        let paths = [directory + "/config", directory + "/credentials"]
        let originals = try paths.map(AWSProfiles.read)
        let profiles = try AWSProfiles(config: originals[0], credentials: originals[1])
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var moved = Set<String>()
        var replacements: [String] = []
        for (index, source) in originals.enumerated() {
            let sections = try AWSProfileChain.sections(source, credentialsFile: index == 1)
            let fields = ["aws_access_key_id", "aws_secret_access_key", "aws_session_token", "aws_security_token"]
            var names = Set<String>()
            for (name, values) in sections where fields.contains(where: { values[$0] != nil }) {
                let pair = try AWSProfileChain.importCredentials(values)
                guard try profiles.credential(name) == pair else {
                    throw AuthorizationFailure("Conflicting keys for AWS profile \(name). Review your AWS files before migrating.")
                }
                names.insert(name)
                moved.insert(name)
            }
            var section = ""
            let lines = source.components(separatedBy: "\n").filter { raw in
                let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if line.hasPrefix("[") && line.hasSuffix("]") {
                    section = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                    if index == 0 && section.hasPrefix("profile ") { section = String(section.dropFirst(8)) }
                    else if index == 0 && section != "default" { section = "" }
                }
                guard names.contains(section), let equal = line.firstIndex(of: "=") else { return true }
                return !fields.contains(line[..<equal].trimmingCharacters(in: .whitespaces).lowercased())
            }
            replacements.append(lines.joined(separator: "\n"))
        }
        for name in moved.sorted() {
            try save(String(decoding: encoder.encode(profiles.credential(name)), as: UTF8.self), AWSProfiles.key(name))
        }
        guard !moved.isEmpty, confirmCleanup() else { return }
        for index in paths.indices where originals[index] != replacements[index] {
            guard try AWSProfiles.read(paths[index]) == originals[index] else {
                throw AuthorizationFailure("The AWS profile file changed during migration. Review it and retry.")
            }
            try Data(replacements[index].utf8).write(to: URL(fileURLWithPath: paths[index]), options: .atomic)
        }
    }

    // gh writes a mapping of hosts, with tokens at the host or users.<login> level.
    // Reject other YAML token shapes instead of guessing which credential they belong to.
    static func githubFile(_ source: String) throws -> (hosts: Set<String>, tokens: [String: String], cleaned: String, accounts: [String: Set<GitHubAccount>]) {
        var hosts = Set<String>(), tokens: [String: String] = [:], kept: [String] = []
        var accounts: [String: Set<GitHubAccount>] = [:]
        var parents: [(indent: Int, key: String)] = []
        for line in source.components(separatedBy: "\n") {
            let field = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if field.isEmpty || field.hasPrefix("#") { kept.append(line); continue }
            guard !line.contains("\t"), let colon = field.firstIndex(of: ":") else {
                throw AuthorizationFailure("Unsupported GitHub CLI hosts file. Review the account configuration before moving tokens.")
            }
            let indent = line.prefix { $0 == " " }.count
            while let last = parents.last, last.indent >= indent { parents.removeLast() }
            let key = String(field[..<colon])
            let value = field[field.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if parents.isEmpty {
                guard value.isEmpty, key.range(of: #"^[A-Za-z0-9.-]+$"#, options: .regularExpression) != nil else {
                    throw AuthorizationFailure("Unsupported GitHub CLI host entry.")
                }
                hosts.insert(key)
                accounts[githubKey(service: key, account: ""), default: []].insert(.init(host: key, login: nil))
            } else if let host = parents.first?.key {
                let path = parents.map(\.key)
                let login = path == [host, "users"] ? key : (path == [host] && key == "user" ? value : "")
                if login.wholeMatch(of: /[a-zA-Z0-9_-]{1,100}/) != nil {
                    accounts[githubKey(service: host, account: login), default: []].insert(.init(host: host, login: login))
                }
            }
            if key == "oauth_token" {
                let path = parents.map(\.key)
                guard let host = path.first, path.count == 1 || (path.count == 3 && path[1] == "users"),
                      value.range(of: #"^[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil else {
                    throw AuthorizationFailure("Unsupported file-based GitHub credential.")
                }
                let account = githubKey(service: host, account: path.count == 3 ? path[2] : "")
                guard tokens.updateValue(value, forKey: account) == nil else { throw AuthorizationFailure("Ambiguous GitHub account.") }
                continue
            }
            guard !field.contains("oauth_token") else { throw AuthorizationFailure("Unsupported file-based GitHub credential.") }
            if value.isEmpty { parents.append((indent, key)) }
            kept.append(line)
        }
        return (hosts, tokens, kept.joined(separator: "\n"), accounts)
    }

    private static func githubKey(service: String, account: String) -> String {
        func part(_ text: String) -> String {
            text.uppercased().split { !$0.isASCII || !($0.isLetter || $0.isNumber) }.joined(separator: "_")
        }
        return "GH_TOKEN_" + part(service) + (account.isEmpty ? "" : "_" + part(account))
    }

    static func githubAccounts() -> [String: Set<GitHubAccount>] {
        let env = ProcessInfo.processInfo.environment
        let directory = env["GH_CONFIG_DIR"] ?? ((env["XDG_CONFIG_HOME"] ?? NSHomeDirectory() + "/.config") + "/gh")
        guard let contents = try? AWSProfiles.read(directory + "/hosts.yml") else { return [:] }
        return (try? githubFile(contents).accounts) ?? [:]
    }

    public static func moveGitHub(confirmCleanup: () -> Bool) throws {
        let path = githubPath
        let original = try AWSProfiles.read(path)
        let file = try githubFile(original)
        let store = VaultStore()
        for (key, token) in file.tokens { try store.insertCredential(token, account: key) }
        for host in file.hosts.union(["github.com"]) {
            for service in [host, "_refreshable:" + host] {
                try copyGitHubService(service, save: store.insertCredential)
            }
        }
        if original != file.cleaned, confirmCleanup() {
            guard try AWSProfiles.read(path) == original else { throw AuthorizationFailure("GitHub accounts changed. Retry migration.") }
            try Data(file.cleaned.utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
        }
    }

    static func copyGitHubService(_ service: String, save: (String, String) throws -> Void) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "gh:" + service,
            kSecReturnPersistentRef as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return }
        guard status == errSecSuccess, let references = result as? [Data] else {
            throw AuthorizationFailure("Could not read GitHub CLI credentials (\(status)).")
        }
        // Password searches can enumerate references, but may only return one secret at a time.
        for reference in references {
            let itemQuery: [String: Any] = [
                kSecValuePersistentRef as String: reference,
                kSecReturnAttributes as String: true, kSecReturnData as String: true
            ]
            var item: CFTypeRef?
            let readStatus = SecItemCopyMatching(itemQuery as CFDictionary, &item)
            guard readStatus == errSecSuccess else {
                throw AuthorizationFailure("Could not read GitHub CLI credentials (\(readStatus)).")
            }
            guard let row = item as? [String: Any],
                  let data = row[kSecValueData as String] as? Data,
                  let raw = String(data: data, encoding: .utf8) else { throw AuthorizationFailure("Invalid GitHub Keychain item.") }
            // The login Keychain omits the account attribute for gh’s active-account item.
            let account = row[kSecAttrAccount as String] as? String ?? ""
            let key = githubKey(service: service, account: account)
            let value: String
            if raw.hasPrefix("go-keyring-base64:") {
                guard let bytes = Data(base64Encoded: String(raw.dropFirst("go-keyring-base64:".count))),
                      let decoded = String(data: bytes, encoding: .utf8) else { throw AuthorizationFailure("Invalid GitHub token encoding.") }
                value = decoded
            } else {
                guard !raw.hasPrefix("go-keyring-encoded:") else { throw AuthorizationFailure("Legacy GitHub token encoding. Sign in with GitHub CLI again before migrating.") }
                value = raw
            }
            guard !value.isEmpty else { throw AuthorizationFailure("Empty GitHub credential.") }
            try save(value, key)
        }
    }
}
