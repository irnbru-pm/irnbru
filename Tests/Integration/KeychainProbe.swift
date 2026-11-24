import Foundation
import Security

@main enum KeychainProbe {
    static func main() {
        let mode = CommandLine.arguments[1]
        let account = CommandLine.arguments[2]
        if mode == "attributes" {
            let store = VaultStore()
            do {
                for (index, defaults) in [KeychainDefaults(), KeychainDefaults(syncEnabled: true, accessibleAfterFirstUnlock: false), KeychainDefaults(syncEnabled: false), KeychainDefaults(syncEnabled: false, accessibleAfterFirstUnlock: false)].enumerated() {
                    let name = account + "-attributes-\(index)"
                    var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "dev.mxcl.irnbru.credentials", kSecAttrAccount as String: name, kSecAttrAccessGroup as String: VaultStore.accessGroup, kSecUseDataProtectionKeychain as String: true]
                    var creation = query.merging(defaults.creationAttributes) { _, new in new }
                    creation[kSecValueData as String] = Data("synthetic".utf8)
                    guard SecItemAdd(creation as CFDictionary, nil) == errSecSuccess else { throw AuthorizationFailure("Cannot create synthetic attribute fixture.") }
                    defer { try? store.delete(name) }
                    try store.write(Data("updated synthetic".utf8), account: name)
                    guard try store.read(name) == Data("updated synthetic".utf8), try store.names().contains(name) else { throw AuthorizationFailure("Cannot read synthetic attribute fixture.") }
                    query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
                    query[kSecReturnAttributes as String] = true
                    var result: CFTypeRef?
                    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
                          let attrs = result as? [String: Any],
                          (attrs[kSecAttrSynchronizable as String] as? Bool ?? false) == defaults.syncEnabled,
                          attrs[kSecAttrAccessible as String] as? String == defaults.creationAttributes[kSecAttrAccessible as String] as? String else { throw AuthorizationFailure("Existing storage attributes changed.") }
                }
                let userName = "TEST_" + UUID().uuidString.replacingOccurrences(of: "-", with: "_")
                try store.addSecret(userName, value: "synthetic user secret")
                defer { try? store.delete("secret/" + userName) }
                guard (try? store.addSecret(userName, value: "replacement")) == nil,
                      try store.userSecret(userName) == "synthetic user secret",
                      try store.secretSummaries().contains(where: { $0.name == userName }) else {
                    throw AuthorizationFailure("User secret or its metadata did not round-trip.")
                }
                let name = account + "-new-secret"
                defer { try? store.delete(name) }
                try store.write(Data("synthetic new secret".utf8), account: name)
                guard try store.read(name) == Data("synthetic new secret".utf8) else { throw AuthorizationFailure("Cannot read newly created secret.") }
                print("All four Keychain attribute combinations preserve settings on replacement"); return
            } catch { print(error.localizedDescription); exit(1) }
        }
        if mode == "seed-aws" || mode == "delete-aws" {
            let store = VaultStore(), key = "AWS_PROFILE_64656661756C74"
            let fixture = "{\"accessKeyID\":\"IRNBRU_SYNTHETIC_INVALID\",\"secretAccessKey\":\"irnbru-synthetic-not-a-real-secret\"}"
            do {
                if mode == "seed-aws" {
                    guard try store.read(key) == nil else { throw AuthorizationFailure("AWS credential exists; refusing replacement.") }
                    try store.write(JSONEncoder().encode(CredentialValue(value: fixture)), account: key)
                } else if let data = try store.read(key) {
                    guard try JSONDecoder().decode(CredentialValue.self, from: data).value == fixture else { throw AuthorizationFailure("Refusing to remove a non-fixture AWS credential.") }
                    try store.delete(key)
                }
                print("AWS fixture \(mode): passed"); return
            } catch { print(error.localizedDescription); exit(1) }
        }
        if mode == "seed-gh" || mode == "delete-gh" {
            let store = VaultStore()
            let key = "GH_TOKEN_IRNBRU_INTEGRATION_INVALID_SYNTHETIC"
            let fixture = "irnbru-synthetic-integration-token-not-a-real-credential"
            do {
                if mode == "seed-gh" {
                    guard try store.read(key) == nil else { throw AuthorizationFailure("Fixture already exists; refusing replacement.") }
                    try store.write(JSONEncoder().encode(CredentialValue(value: fixture)), account: key)
                } else {
                    for candidate in [key, "GH_TOKEN_IRNBRU_INTEGRATION_INVALID"] {
                        if let data = try store.read(candidate) {
                            guard try JSONDecoder().decode(CredentialValue.self, from: data).value == fixture else { throw AuthorizationFailure("Refusing to remove a non-fixture credential.") }
                            try store.delete(candidate)
                        }
                    }
                }
                print("GitHub fixture \(mode): passed"); return
            } catch { print(error.localizedDescription); exit(1) }
        }
        let service = CommandLine.arguments.count > 3 ? CommandLine.arguments[3] : "dev.mxcl.irnbru.signing-validation"
        guard ["dev.mxcl.irnbru.signing-validation", "dev.mxcl.irnbru.aws-sso", "dev.mxcl.irnbru.gcloud-oauth"].contains(service) else { exit(5) }
        let store = VaultStore(service: service)
        let sentinel = Data("Synthetic IrnBru signing validation value".utf8)
        do {
            switch mode {
            case "google-import":
                guard service == "dev.mxcl.irnbru.gcloud-oauth", try store.read(account) == nil else { exit(2) }
                let original = Data(#"{"refresh_token":"fixture"}"#.utf8)
                try store.insertGoogleCredential(original, account: account)
                defer { try? store.delete(account) }
                try store.insertGoogleCredential(Data(#"{ "refresh_token": "fixture" }"#.utf8), account: account)
                guard (try? store.insertGoogleCredential(Data(#"{"refresh_token":"other"}"#.utf8), account: account)) == nil,
                      try store.read(account) == original else { exit(2) }
            case "write": try store.write(sentinel, account: account)
            case "read":
                guard try store.read(account) == sentinel else { exit(2) }
                if service != "dev.mxcl.irnbru.signing-validation" {
                    let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                        kSecAttrAccount as String: account, kSecAttrAccessGroup as String: VaultStore.accessGroup,
                        kSecUseDataProtectionKeychain as String: true, kSecReturnAttributes as String: true]
                    var result: CFTypeRef?
                    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
                          let attributes = result as? [String: Any],
                          (attributes[kSecAttrSynchronizable as String] as? Bool ?? false) == false,
                          attributes[kSecAttrAccessible as String] as? String == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String else {
                        throw AuthorizationFailure("SSO session must stay on this device.")
                    }
                }
            case "delete": try store.delete(account)
            case "absent": guard try store.read(account) == nil else { exit(3) }
            case "reject":
                _ = try store.read(account)
                print("ERROR: unentitled process was allowed to query the private group"); exit(4)
            default: exit(5)
            }
            print("Keychain \(mode): passed")
        } catch {
            if mode == "reject", error.localizedDescription.contains("-34018") {
                print("Unentitled role rejected by Keychain"); return
            }
            print("Keychain validation failed: \(error.localizedDescription)"); exit(1)
        }
    }
}
