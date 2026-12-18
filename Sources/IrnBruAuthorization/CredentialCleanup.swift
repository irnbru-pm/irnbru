import CryptoKit
import Foundation
import Security
import SQLite3

/// A reviewed local cleanup target. Never retain token values in the onboarding UI.
public struct CredentialCleanup: Sendable {
    public let tool: CredentialTool
    public let location: String
    // Keep the exact opaque Security handle alive across the scan and confirmation.
    // A new service query could select a different account or a replacement item.
    private struct LegacyItem: @unchecked Sendable {
        let reference: SecKeychainItem
    }

    private let remove: @Sendable () throws -> Void

    public func delete() throws { try remove() }

    public static func scan(tools: Set<CredentialTool>) -> [Self] {
        scan(tools: tools, home: NSHomeDirectory(), environment: ProcessInfo.processInfo.environment)
    }

    static func scan(tools: Set<CredentialTool>, home: String, environment: [String: String], keychain: SecKeychain? = nil) -> [Self] {
        let config = environment["XDG_CONFIG_HOME"] ?? home + "/.config"
        let data = environment["XDG_DATA_HOME"] ?? home + "/.local/share"
        let support = home + "/Library/Application Support"
        let preferences = home + "/Library/Preferences"
        var findings: [Self] = []
        func files(_ tool: CredentialTool, _ paths: [String], _ format: Format) {
            guard tools.contains(tool) else { return }
            for path in Set(paths).sorted() {
                guard let original = read(path), format.cleaned(original) != nil else { continue }
                let digest = SHA256.hash(data: original)
                let location = path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
                findings.append(Self(tool: tool, location: location) {
                    guard let current = read(path), SHA256.hash(data: current) == digest,
                          let replacement = format.cleaned(current) else { throw changed }
                    let url = URL(fileURLWithPath: path)
                    if format == .token {
                        guard unlink(path) == 0 else { throw changed }
                    } else {
                        try replacement.write(to: url, options: .atomic)
                    }
                })
            }
        }
        func json(_ tool: CredentialTool, _ paths: [String], _ keys: Set<String>) {
            files(tool, paths, .json(keys))
        }
        func legacy(_ tool: CredentialTool, _ service: String, _ account: String? = nil) {
            guard tools.contains(tool) else { return }
            for item in exposedItems(service, account: account, keychain: keychain) {
                let reviewed = LegacyItem(reference: item)
                let location = "Keychain · " + service + (account.map { " (\($0))" } ?? "")
                findings.append(Self(tool: tool, location: location) {
                    guard trustsSecurity(reviewed.reference) else { throw changed }
                    guard SecKeychainItemDelete(reviewed.reference) == errSecSuccess else {
                        throw AuthorizationFailure("Couldn’t delete the Keychain item for " + service + ".")
                    }
                })
            }
        }

        if tools.contains(.gh) {
            let gh = (environment["GH_CONFIG_DIR"] ?? config + "/gh") + "/hosts.yml"
            files(.gh, [gh], .github)
            let hosts = read(gh).flatMap { String(data: $0, encoding: .utf8) }?.split(whereSeparator: \.isNewline).compactMap { line in
                line.wholeMatch(of: /([A-Za-z0-9.-]+):\s*(?:#.*)?/).map { String($0.output.1) }
            } ?? []
            for host in Set(hosts).union(["github.com"]).sorted() {
                legacy(.gh, "gh:" + host)
                legacy(.gh, "gh:_refreshable:" + host)
            }
        }
        files(.aws, [home + "/.aws/config", home + "/.aws/credentials",
                     environment["AWS_CONFIG_FILE"], environment["AWS_SHARED_CREDENTIALS_FILE"]].compactMap { $0 }, .aws)
        if tools.contains(.aws) {
            let awsCaches = [home + "/.aws/sso/cache", home + "/.aws/cli/cache",
                             environment["AWS_LOGIN_CACHE_DIRECTORY"] ?? home + "/.aws/login/cache"]
            json(.aws, awsCaches.flatMap { children($0, suffix: ".json") },
                 ["accessToken", "refreshToken", "SecretAccessKey", "SessionToken", "secretAccessKey", "sessionToken", "clientSecret"])
        }

        let azure = environment["AZURE_CONFIG_DIR"] ?? home + "/.azure"
        json(.az, ["msal_token_cache.json", "accessTokens.json", "service_principal_entries.json"].map { azure + "/" + $0 },
             ["secret", "accessToken", "refreshToken", "access_token", "refresh_token", "client_secret", "clientSecret", "password"])
        if tools.contains(.cf) {
            let cloudflare = [preferences + "/cloudflare/config", config + "/cloudflare/config"]
            json(.cf, cloudflare.flatMap { children($0, suffix: ".json") }, ["oauth_token", "refresh_token", "api_token"])
            var accounts = Set<String>()
            for path in Set(cloudflare.flatMap { children($0, suffix: ".enc") }).sorted() {
                let account = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
                if let contents = read(path), !contents.isEmpty, accounts.insert(account).inserted {
                    legacy(.cf, "cloudflare", account)
                }
            }
        }

        var doctlPaths = [support + "/doctl/config.yaml", config + "/doctl/config.yaml", home + "/.config/doctl/config.yaml"]
        // The app cannot resolve a relative path against the original shell's working directory.
        if let path = environment["DIGITALOCEAN_CONFIG"], path.hasPrefix("/") { doctlPaths.append(path) }
        files(.doctl, doctlPaths, .doctl)
        json(.firebase, [config + "/configstore/firebase-tools.json", home + "/.config/configstore/firebase-tools.json"],
             ["access_token", "refresh_token"])
        let fly = environment["FLY_CONFIG_DIR"] ?? home + "/.fly"
        files(.fly, [fly + "/config.yml"], .fly)
        if tools.contains(.gcloud) {
            let google = environment["CLOUDSDK_CONFIG"] ?? home + "/.config/gcloud"
            let legacyGoogle = children(google + "/legacy_credentials").flatMap { account in
                [account + "/adc.json", account + "/.boto"]
            }
            json(.gcloud, [google + "/application_default_credentials.json"] + legacyGoogle.filter { $0.hasSuffix(".json") },
                 ["refresh_token", "private_key"])
            files(.gcloud, legacyGoogle.filter { $0.hasSuffix("/.boto") }, .boto)
            for table in ["credentials", "access_tokens"] {
                let path = google + "/" + table + ".db"
                guard let digest = try? database(path, table: table, deleting: nil) else { continue }
                findings.append(Self(tool: .gcloud, location: path) {
                    _ = try database(path, table: table, deleting: digest)
                })
            }
        }

        files(.railway, ["config.json", "config-staging.json", "config-dev.json"].map { home + "/.railway/" + $0 }, .railway)
        var supabasePaths = [home + "/.supabase/access-token"]
        if let directory = environment["SUPABASE_HOME"], directory.hasPrefix("/") {
            supabasePaths.append(URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent("access-token").path)
        }
        files(.supabase, supabasePaths, .token)
        for account in ["supabase", "access-token"] { legacy(.supabase, "Supabase CLI", account) }
        json(.vercel, [support + "/com.vercel.cli/auth.json", support + "/now/auth.json",
                       data + "/com.vercel.cli/auth.json", data + "/now/auth.json",
                       home + "/.vercel/auth.json", home + "/.now/auth.json"], ["token", "refreshToken"])
        files(.keyring, [data + "/python_keyring/keyring_pass.cfg", support + "/Python Keyring/keyring_pass.cfg"], .keyring)
        return findings
    }

    private static var changed: AuthorizationFailure {
        AuthorizationFailure("The credentials changed or are unavailable. Review the remaining items and try again.")
    }

    private enum Format: Equatable, Sendable {
        case json(Set<String>), railway, token, aws, github, doctl, fly, boto, keyring

        func cleaned(_ original: Data) -> Data? {
            switch self {
            case .json(let keys):
                guard let root = try? JSONSerialization.jsonObject(with: original),
                      let cleaned = scrub(root, keys: keys) else { return nil }
                return try? JSONSerialization.data(withJSONObject: cleaned, options: [.prettyPrinted, .sortedKeys])
            case .railway:
                guard var root = try? JSONSerialization.jsonObject(with: original) as? [String: Any],
                      let user = root["user"],
                      let cleaned = scrub(user, keys: ["token", "accessToken", "refreshToken", "access_token", "refresh_token"]) else { return nil }
                root["user"] = cleaned
                return try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
            default: break
            }
            guard let text = String(data: original, encoding: .utf8) else { return nil }
            if self == .token { return isSecret(text) ? Data() : nil }
            let separator: Character = [.aws, .boto, .keyring].contains(self) ? "=" : ":"
            var inContexts = false
            var refreshableIndent: Int?
            let lines = text.components(separatedBy: "\n")
            // A public access key ID alone is not an exposed credential.
            var secretSections = Set<Int>()
            var section = 0
            if self == .aws {
                for line in lines {
                    let field = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    if field.hasPrefix("[") { section += 1 }
                    guard let split = field.firstIndex(of: "="),
                          ["aws_secret_access_key", "aws_session_token", "aws_security_token"].contains(
                            field[..<split].trimmingCharacters(in: .whitespaces).lowercased()),
                          isSecret(String(field[field.index(after: split)...])) else { continue }
                    secretSections.insert(section)
                }
                section = 0
            }
            let kept = lines.filter { line in
                let field = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if field.hasPrefix("[") { section += 1 }
                guard !field.hasPrefix("#"), !field.hasPrefix(";"), !field.hasPrefix("["),
                      let split = field.firstIndex(of: separator) else { return true }
                let key = field[..<split].trimmingCharacters(in: .whitespaces)
                let value = field[field.index(after: split)...].trimmingCharacters(in: .whitespacesAndNewlines)
                if self == .doctl && line.first?.isWhitespace == false { inContexts = key == "auth-contexts" }
                if self == .github {
                    let indent = line.prefix { $0 == " " }.count
                    if let parent = refreshableIndent, indent <= parent { refreshableIndent = nil }
                    if key == "refreshable_oauth_token", value.isEmpty || value.hasPrefix("#") {
                        refreshableIndent = indent
                    }
                }
                guard isSecret(value) else { return true }
                switch self {
                case .aws: return !secretSections.contains(section) || !["aws_access_key_id", "aws_secret_access_key", "aws_session_token", "aws_security_token"].contains(key.lowercased())
                case .github:
                    if refreshableIndent != nil && ["access_token", "refresh_token"].contains(key) { return false }
                    return key != "oauth_token"
                case .doctl: return key != "access-token" && !(inContexts && line.first?.isWhitespace == true)
                case .fly: return key != "access_token"
                case .boto: return key != "gs_oauth2_refresh_token"
                case .keyring: return false
                default: return true
                }
            }
            return kept.count == lines.count ? nil : Data(kept.joined(separator: "\n").utf8)
        }

        // Return nil for unchanged subtrees, including IrnBru placeholders.
        private func scrub(_ object: Any, keys: Set<String>) -> Any? {
            var changed = false
            if var dictionary = object as? [String: Any] {
                for (key, value) in dictionary {
                    if keys.contains(key), let scalar = value as? String, isSecret(scalar) {
                        dictionary.removeValue(forKey: key)
                    } else if let child = scrub(value, keys: keys) {
                        dictionary[key] = child
                    } else { continue }
                    changed = true
                }
                return changed ? dictionary : nil
            }
            if var array = object as? [Any] {
                for index in array.indices {
                    if let child = scrub(array[index], keys: keys) {
                        array[index] = child
                        changed = true
                    }
                }
                return changed ? array : nil
            }
            return nil
        }
    }

    private static func children(_ directory: String, suffix: String = "") -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? [])
            .filter { $0.hasSuffix(suffix) }.map { directory + "/" + $0 }
    }

    private static func read(_ path: String) -> Data? {
        let fd = open(path, O_NOFOLLOW | O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        let limit = 4 * 1024 * 1024
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= limit,
              let bytes = try? file.read(upToCount: limit + 1), bytes.count <= limit else { return nil }
        return bytes
    }

    private static func isSecret(_ scalar: String) -> Bool {
        let value = scalar.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = value.first, first != "#" else { return false }
        let unquoted: String
        if first == "\"" || first == "'" {
            unquoted = String(value.dropFirst().prefix { $0 != first })
        } else {
            unquoted = String(value.split(separator: "#", maxSplits: 1)[0]).trimmingCharacters(in: .whitespaces)
        }
        return !unquoted.isEmpty && !["null", "~", "@av", "@irnbru"].contains(unquoted.lowercased())
    }

    // Hash only matching rows, then check the same selection under SQLite's writer lock.
    private static func database(_ path: String, table: String, deleting expected: SHA256.Digest?) throws -> SHA256.Digest {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw changed }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        let flags = expected == nil ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE
        // SQLite rejects symlinks in any component, including macOS’s /var alias.
        let url = URL(fileURLWithPath: path)
        guard let directory = realpath(url.deletingLastPathComponent().path, nil) else { throw changed }
        defer { free(directory) }
        let resolved = String(cString: directory) + "/" + url.lastPathComponent
        guard sqlite3_open_v2(resolved, &db, flags | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK else { throw changed }
        func execute(_ sql: String) throws {
            guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw changed }
        }
        try execute("PRAGMA trusted_schema=OFF")
        if expected != nil { try execute("BEGIN IMMEDIATE") }
        let condition = table == "credentials" ? """
            CASE WHEN json_valid(CAST(value AS TEXT)) THEN
                coalesce(json_extract(CAST(value AS TEXT), '$.refresh_token'), '') != '' OR
                coalesce(json_extract(CAST(value AS TEXT), '$.private_key'), '') != ''
            END
            """ : "length(access_token) > 0"
        let selection = "FROM \(table) WHERE (\(condition)) AND NOT EXISTS (SELECT 1 FROM sqlite_master WHERE type='trigger')"
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, "SELECT * \(selection) ORDER BY account_id", -1, &statement, nil) == SQLITE_OK else { throw changed }
        var hash = SHA256(), count = 0
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else { throw changed }
            count += 1
            for index in 0..<sqlite3_column_count(statement) {
                let bytes = sqlite3_column_blob(statement, index)
                let size = Int(sqlite3_column_bytes(statement, index))
                withUnsafeBytes(of: size) { hash.update(bufferPointer: $0) }
                if let bytes { hash.update(bufferPointer: UnsafeRawBufferPointer(start: bytes, count: size)) }
            }
        }
        guard count > 0 else { throw changed }
        let digest = hash.finalize()
        if let expected {
            guard digest == expected else { throw changed }
            try execute("DELETE \(selection)")
            guard sqlite3_changes(db) == count else { throw changed }
            try execute("COMMIT")
        }
        return digest
    }

    // Inspect the legacy item's decrypt ACL. A secret read could prompt or expose the token.
    private static func exposedItems(_ service: String, account: String? = nil, keychain: SecKeychain? = nil) -> [SecKeychainItem] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecReturnRef as String: true, kSecMatchLimit as String: kSecMatchLimitAll
        ]
        if let account { query[kSecAttrAccount as String] = account }
        if let keychain { query[kSecMatchSearchList as String] = [keychain] }
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let items = result as? [SecKeychainItem] else { return [] }
        return items.filter(trustsSecurity)
    }

    private static func trustsSecurity(_ item: SecKeychainItem) -> Bool {
        var keychain: SecKeychain?
        var status: SecKeychainStatus = 0
        var access: SecAccess?
        guard SecKeychainItemCopyKeychain(item, &keychain) == errSecSuccess, let keychain,
              SecKeychainGetStatus(keychain, &status) == errSecSuccess, status & SecKeychainStatus(kSecUnlockStateStatus) != 0,
              SecKeychainItemCopyAccess(item, &access) == errSecSuccess, let access,
              let entries = SecAccessCopyMatchingACLList(access, kSecACLAuthorizationDecrypt) as? [SecACL] else { return false }
        return entries.contains { entry in
            var applications: CFArray?
            var description: CFString?
            var prompt: SecKeychainPromptSelector = []
            guard SecACLCopyContents(entry, &applications, &description, &prompt) == errSecSuccess else { return false }
            guard let applications else { return prompt.isEmpty }
            return (applications as? [SecTrustedApplication])?.contains { application in
                var bytes: CFData?
                guard SecTrustedApplicationCopyData(application, &bytes) == errSecSuccess, let bytes else { return false }
                return (bytes as Data).prefix { $0 != 0 }.elementsEqual("/usr/bin/security".utf8)
            } ?? false
        }
    }
}
