import Foundation
import Security

extension CloudLoginMigration {
    static func token(_ value: Any?) -> Bool {
        guard let s = value as? String, !s.isEmpty, s != "@av" else { return false }
        return s.utf8.allSatisfy { (33...126).contains($0) }
    }

    static func record(_ root: [String: Any], keys: Set<String>, projects: Data? = nil) throws -> Import {
        let value = try JSONSerialization.data(withJSONObject: root.filter { keys.contains($0.key) }, options: [.sortedKeys])
        guard value.count <= 65536 else { throw AuthorizationFailure("Login exceeds the protected worker’s size limit.") }
        let cleaned = try JSONSerialization.data(withJSONObject: root.filter { !keys.contains($0.key) },
                                                  options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return Import(value: value, cleaned: cleaned, projects: projects, flyLoginTime: nil)
    }

    static func firebaseLogin(_ source: String) throws -> Import {
        let root = try object(source)
        let invalid = AuthorizationFailure("Incomplete Firebase accounts. Finish signing in before importing.")
        guard root["tempLoginState"] == nil,
              let others = (root["additionalAccounts"] ?? []) as? [[String: Any]] else { throw invalid }
        var emails = Set<String>()
        for account in [root] + others {
            guard let user = account["user"] as? [String: Any], let email = user["email"] as? String,
                  email.contains("@"), emails.insert(email.lowercased()).inserted,
                  let tokens = account["tokens"] as? [String: Any], token(tokens["refresh_token"]),
                  tokens["access_token"] == nil || token(tokens["access_token"]) else { throw invalid }
        }
        var settings = [String: [String: String]]()
        for name in ["activeAccounts", "activeProjects"] where root[name] != nil {
            guard let mapping = root[name] as? [String: String] else { throw invalid }
            settings[name] = mapping
        }
        let projects = settings.isEmpty ? nil : try JSONEncoder().encode(settings)
        return try record(root, keys: ["user", "tokens", "additionalAccounts", "session", "loginScopes"], projects: projects)
    }

    static func vercelLogin(_ source: String) throws -> Import {
        let root = try object(source)
        let keys: Set<String> = ["token", "userId", "refreshToken", "expiresAt", "user", "cachedUser"]
        guard Set(root.keys).subtracting(keys).isSubset(of: ["// Note", "// Docs"]),
              root["cachedUser"] == nil || root["cachedUser"] is [String: Any],
              token(root["token"]), root["refreshToken"] == nil || token(root["refreshToken"]),
              root["userId"] == nil || token(root["userId"]),
              root["expiresAt"] == nil || (root["expiresAt"] is NSNumber && !(root["expiresAt"] is Bool)) else {
            throw AuthorizationFailure("Unsupported Vercel login. Check the default auth.json file.")
        }
        return try record(root, keys: keys)
    }

    struct LocalLoginItem: Equatable {
        let reference: Data
        let value: String
        let service: String
        let account: String

        init(reference: Data, value: String, service: String = "Supabase CLI", account: String = "supabase") {
            self.reference = reference
            self.value = value
            self.service = service
            self.account = account
        }

        static func supabase() throws -> [Self] {
            try ["supabase", "access-token"].compactMap { account in
                try load(service: "Supabase CLI", account: account)
            }
        }

        static func load(service: String, account: String) throws -> Self? {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                kSecAttrAccount as String: account, kSecReturnPersistentRef as String: true,
                kSecReturnAttributes as String: true
            ]
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            if status == errSecItemNotFound { return nil }
            guard status == errSecSuccess, let row = result as? [String: Any],
                  row[kSecAttrSynchronizable as String] as? Bool != true,
                  let ref = row[kSecValuePersistentRef as String] as? Data else {
                throw AuthorizationFailure("Couldn’t verify the original CLI Keychain item.")
            }
            let value: String
            if service == "Supabase CLI" {
                value = try securityPassword(service: service, account: account)
            } else {
                var secret: CFTypeRef?
                var secretQuery = query
                secretQuery[kSecReturnAttributes as String] = false
                secretQuery[kSecReturnPersistentRef as String] = false
                secretQuery[kSecReturnData as String] = true
                guard LegacyKeychainRead.item(secretQuery, result: &secret) == errSecSuccess,
                      let bytes = secret as? Data,
                      let decoded = String(data: bytes, encoding: .utf8) else {
                    throw AuthorizationFailure("Couldn’t read the original CLI Keychain item.")
                }
                value = decoded
            }
            return Self(reference: ref, value: value, service: service, account: account)
        }

        static func remove(_ item: Self) throws {
            if item.service == "Supabase CLI" {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
                process.arguments = ["delete-generic-password", "-s", item.service, "-a", item.account]
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                try process.run()
                process.waitUntilExit()
                guard process.terminationStatus == 0 else {
                    throw AuthorizationFailure("Couldn’t remove the Supabase CLI Keychain item.")
                }
                return
            }
            guard SecItemDelete([kSecValuePersistentRef as String: item.reference] as CFDictionary) == errSecSuccess else {
                throw AuthorizationFailure("Couldn’t remove the original CLI Keychain item.")
            }
        }

        static func securityPassword(service: String, account: String, executable: String = "/usr/bin/security") throws -> String {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = ["find-generic-password", "-s", service, "-a", account, "-w"]
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0, data.count <= 65536,
                  let value = String(data: data, encoding: .utf8) else {
                throw AuthorizationFailure("Couldn’t read the original CLI Keychain item with macOS security.")
            }
            return value.trimmingCharacters(in: .newlines)
        }
    }

    static func supabaseLogin(_ source: String, _ items: [LocalLoginItem]) throws -> Import {
        let prefix = "go-keyring-base64:"
        var tokens = Set(items.map { item in
            if item.value.hasPrefix(prefix), let data = Data(base64Encoded: String(item.value.dropFirst(prefix.count))) {
                return String(decoding: data, as: UTF8.self)
            }
            return item.value
        })
        if !source.isEmpty { tokens.insert(source.trimmingCharacters(in: .whitespacesAndNewlines)) }
        guard tokens.count == 1, let token = tokens.first,
              token.wholeMatch(of: #/sbp_(?:oauth_|v0_)?[a-f0-9]{40}/#) != nil else {
            throw AuthorizationFailure("Missing, conflicting or unsupported Supabase logins. Review the default profile.")
        }
        return try record(["token": token], keys: ["token"])
    }
}
