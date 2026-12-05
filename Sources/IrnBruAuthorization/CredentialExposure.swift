import Foundation
import Security
import SQLite3

public struct CredentialExposure: Equatable, Sendable {
    public let tool: CredentialTool
    public let location: String

    public static func scan() -> [Self] {
        scan(home: NSHomeDirectory(), environment: ProcessInfo.processInfo.environment, checkKeychain: { trustsSecurity($0, account: $1) })
    }

    static func scan(home: String, environment: [String: String], checkKeychain: (String, String?) -> Bool) -> [Self] {
        let config = environment["XDG_CONFIG_HOME"] ?? home + "/.config"
        let data = environment["XDG_DATA_HOME"] ?? home + "/.local/share"
        let support = home + "/Library/Application Support"
        let preferences = home + "/Library/Preferences"
        var findings: [Self] = []
        func check(_ tool: CredentialTool, _ paths: [String], _ matches: (String) -> Bool) {
            for path in Set(paths).sorted() where matches(path) {
                let location = path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
                findings.append(Self(tool: tool, location: location))
            }
        }
        func json(_ tool: CredentialTool, _ paths: [String], _ keys: Set<String>) {
            check(tool, paths) { path in
                guard let text = read(path), let value = try? JSONSerialization.jsonObject(with: Data(text.utf8)) else { return false }
                return hasSecret(value, keys: keys)
            }
        }
        func fields(_ tool: CredentialTool, _ paths: [String], _ pattern: Regex<(Substring, Substring)>) {
            check(tool, paths) { path in
                read(path)?.split(whereSeparator: \.isNewline).contains { line in
                    line.wholeMatch(of: pattern).map { isSecret(String($0.output.1)) } ?? false
                } ?? false
            }
        }

        let gh = (environment["GH_CONFIG_DIR"] ?? config + "/gh") + "/hosts.yml"
        fields(.gh, [gh], /\s*oauth_token\s*:\s*(.*?)\s*/)
        let configuredHosts = read(gh)?.split(whereSeparator: \.isNewline).compactMap { line in
            line.wholeMatch(of: /([A-Za-z0-9.-]+):\s*(?:#.*)?/).map { String($0.output.1) }
        } ?? []
        let hosts = Set(configuredHosts).union(["github.com"])
        for host in hosts.sorted() {
            for service in ["gh:" + host, "gh:_refreshable:" + host] where checkKeychain(service, nil) {
                findings.append(Self(tool: .gh, location: "Keychain · \(service) · readable by /usr/bin/security"))
            }
        }

        fields(.aws, [home + "/.aws/config", home + "/.aws/credentials",
                      environment["AWS_CONFIG_FILE"], environment["AWS_SHARED_CREDENTIALS_FILE"]].compactMap { $0 },
               /\s*(?:aws_secret_access_key|aws_session_token)\s*=\s*(.*?)\s*/)
        let awsCaches = [home + "/.aws/sso/cache", home + "/.aws/cli/cache",
                         environment["AWS_LOGIN_CACHE_DIRECTORY"] ?? home + "/.aws/login/cache"]
        json(.aws, awsCaches.flatMap { children($0, suffix: ".json") },
             ["accessToken", "refreshToken", "SecretAccessKey", "SessionToken", "secretAccessKey", "sessionToken", "clientSecret"])

        let azure = environment["AZURE_CONFIG_DIR"] ?? home + "/.azure"
        json(.az, ["msal_token_cache.json", "accessTokens.json", "service_principal_entries.json"].map { azure + "/" + $0 },
             ["secret", "accessToken", "refreshToken", "access_token", "refresh_token", "client_secret", "clientSecret", "password"])
        let cloudflare = [preferences + "/cloudflare/config", config + "/cloudflare/config"]
        json(.cf, cloudflare.flatMap { children($0, suffix: ".json") }, ["oauth_token", "refresh_token", "api_token"])
        for path in Set(cloudflare.flatMap { children($0, suffix: ".enc") }).sorted() {
            let account = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            var info = stat()
            if stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0,
               access(path, R_OK) == 0, checkKeychain("cloudflare", account) {
                findings.append(Self(tool: .cf, location: path + " · encryption key readable by /usr/bin/security"))
            }
        }
        check(.doctl, [support + "/doctl/config.yaml", config + "/doctl/config.yaml", home + "/.config/doctl/config.yaml"]) {
            guard let text = read($0) else { return false }
            var inContexts = false
            for line in text.split(whereSeparator: \.isNewline) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty, !trimmed.hasPrefix("#"),
                      let separator = trimmed.firstIndex(of: ":") else { continue }
                let key = trimmed[..<separator]
                if line.first?.isWhitespace == false { inContexts = key == "auth-contexts" }
                if key == "access-token" || inContexts && line.first?.isWhitespace == true {
                    if isSecret(String(trimmed[trimmed.index(after: separator)...])) { return true }
                }
            }
            return false
        }
        json(.firebase, [config + "/configstore/firebase-tools.json", home + "/.config/configstore/firebase-tools.json"],
             ["access_token", "refresh_token"])
        let fly = environment["FLY_CONFIG_DIR"] ?? home + "/.fly"
        fields(.fly, [fly + "/config.yml"], /\s*access_token\s*:\s*(.*?)\s*/)

        let google = environment["CLOUDSDK_CONFIG"] ?? home + "/.config/gcloud"
        let legacyGoogle = children(google + "/legacy_credentials").flatMap { account in
            [account + "/adc.json", account + "/.boto"]
        }
        json(.gcloud, [google + "/application_default_credentials.json"] + legacyGoogle.filter { $0.hasSuffix(".json") },
             ["refresh_token", "private_key"])
        fields(.gcloud, legacyGoogle.filter { $0.hasSuffix("/.boto") }, /\s*gs_oauth2_refresh_token\s*=\s*(.*?)\s*/)
        check(.gcloud, [google + "/credentials.db"]) { databaseContains($0, sql: """
            SELECT 1 FROM credentials
            WHERE CASE WHEN json_valid(CAST(value AS TEXT)) THEN
                coalesce(json_extract(CAST(value AS TEXT), '$.refresh_token'), '') != '' OR
                coalesce(json_extract(CAST(value AS TEXT), '$.private_key'), '') != ''
            END LIMIT 1
            """) }
        check(.gcloud, [google + "/access_tokens.db"]) {
            databaseContains($0, sql: "SELECT 1 FROM access_tokens WHERE length(access_token) > 0 LIMIT 1")
        }

        check(.railway, ["config.json", "config-staging.json", "config-dev.json"].map { home + "/.railway/" + $0 }) {
            guard let text = read($0), let root = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any],
                  let user = root["user"] else { return false }
            return hasSecret(user, keys: ["token", "accessToken", "refreshToken", "access_token", "refresh_token"])
        }
        check(.supabase, [home + "/.supabase/access-token"] + (environment["SUPABASE_HOME"].map { [$0 + "/access-token"] } ?? [])) {
            read($0).map(isSecret) ?? false
        }
        for account in ["supabase", "access-token"] where checkKeychain("Supabase CLI", account) {
            findings.append(Self(tool: .supabase, location: "Keychain · Supabase CLI (\(account)) · readable by /usr/bin/security"))
        }
        json(.vercel, [support + "/com.vercel.cli/auth.json", support + "/now/auth.json",
                       data + "/com.vercel.cli/auth.json", data + "/now/auth.json",
                       home + "/.vercel/auth.json", home + "/.now/auth.json"], ["token", "refreshToken"])
        fields(.keyring, [data + "/python_keyring/keyring_pass.cfg", support + "/Python Keyring/keyring_pass.cfg"],
               /\s*[^#;\[=][^=]*=\s*(.*?)\s*/)
        return findings
    }

    private static func children(_ directory: String, suffix: String = "") -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? [])
            .filter { $0.hasSuffix(suffix) }.map { directory + "/" + $0 }
    }

    private static func read(_ path: String) -> String? {
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        let limit = 4 * 1024 * 1024
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= limit,
              let bytes = try? file.read(upToCount: limit + 1), bytes.count <= limit else { return nil }
        return String(data: bytes, encoding: .utf8)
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

    private static func hasSecret(_ object: Any, keys: Set<String>) -> Bool {
        if let fields = object as? [String: Any] {
            return fields.contains { key, value in
                (keys.contains(key) && (value as? String).map(isSecret) == true) || hasSecret(value, keys: keys)
            }
        }
        return (object as? [Any])?.contains { hasSecret($0, keys: keys) } ?? false
    }

    private static func databaseContains(_ path: String, sql: String) -> Bool {
        var info = stat()
        guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return false }
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        guard sqlite3_open_v2(path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return false }
        guard sqlite3_exec(database, "PRAGMA trusted_schema=OFF", nil, nil, nil) == SQLITE_OK else { return false }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        return sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK && sqlite3_step(statement) == SQLITE_ROW
    }

    // Inspect the legacy item's decrypt ACL. A secret read could prompt or expose the token.
    static func trustsSecurity(_ service: String, account: String? = nil, keychain: SecKeychain? = nil) -> Bool {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecReturnRef as String: true, kSecMatchLimit as String: kSecMatchLimitAll
        ]
        if let account { query[kSecAttrAccount as String] = account }
        if let keychain { query[kSecMatchSearchList as String] = [keychain] }
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let items = result as? [SecKeychainItem] else { return false }
        return items.contains { item in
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
}
