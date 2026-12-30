import CryptoKit
import Foundation

extension CloudLoginMigration {
    // MSAL serializes one cache per cloud. Never split a cache, or take a token
    // from another application just because it shares the same home account.
    static func azureLogin(_ source: String, profile: String) throws -> Import {
        let root = try object(source)
        let invalid = AuthorizationFailure("This isn’t a complete Azure CLI public cloud user cache. Sign in with az login.")
        let kinds: Set<String> = ["Account", "AccessToken", "RefreshToken", "IdToken", "AppMetadata"]
        guard Set(root.keys).isSubset(of: kinds),
              let accounts = root["Account"] as? [String: [String: Any]], !accounts.isEmpty,
              let refresh = root["RefreshToken"] as? [String: [String: Any]], !refresh.isEmpty else { throw invalid }
        let owners = Set(accounts.values.compactMap { $0["home_account_id"] as? String })
        var renewable = Set<String>()
        for (kind, bucket) in root {
            guard let entries = bucket as? [String: [String: Any]] else { throw invalid }
            for entry in entries.values {
                guard let environment = entry["environment"] as? String,
                      ["login.microsoftonline.com", "login.windows.net"].contains(environment) else { throw invalid }
                if kind != "Account" {
                    guard entry["client_id"] as? String == "04b07795-8ddb-461a-bbee-02f9e1bf7b46" else { throw invalid }
                }
                if kind == "AppMetadata" { continue }
                guard let owner = entry["home_account_id"] as? String, !owner.isEmpty, owners.contains(owner) else { throw invalid }
                if kind == "Account" { continue }
                guard entry["credential_type"] as? String == kind, token(entry["secret"]) else { throw invalid }
                if kind == "RefreshToken" { renewable.insert(owner) }
            }
        }
        guard owners == renewable else { throw invalid }
        return try record(root, keys: kinds, projects: subscriptions(profile, accounts: Array(accounts.values)))
    }

    static func cloudflareLogin(_ source: String) throws -> Import {
        try CloudflareContext.validateCredential(source)
        let root = try object(source)
        return try record(root, keys: Set(root.keys))
    }

    static func cloudflareEncryptedLogin(_ source: String, keyEnvelope: String) throws -> Import {
        let invalid = AuthorizationFailure("Couldn’t decrypt the default Cloudflare profile. Sign in again with cf auth login.")
        guard let keyRecord = try? object(keyEnvelope), keyRecord["v"] as? Int == 1,
              let encodedKey = keyRecord["key"] as? String,
              let key = Data(base64Encoded: encodedKey), key.count == 32,
              let envelope = try? object(source), envelope["v"] as? Int == 1,
              envelope["alg"] as? String == "AES-256-GCM",
              let encodedIV = envelope["iv"] as? String,
              let encodedTag = envelope["tag"] as? String,
              let encodedCiphertext = envelope["ciphertext"] as? String,
              let iv = Data(base64Encoded: encodedIV), iv.count == 12,
              let tag = Data(base64Encoded: encodedTag), tag.count == 16,
              let ciphertext = Data(base64Encoded: encodedCiphertext),
              let nonce = try? AES.GCM.Nonce(data: iv),
              let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag),
              let plaintext = try? AES.GCM.open(box, using: SymmetricKey(data: key)),
              let login = String(data: plaintext, encoding: .utf8) else { throw invalid }
        return try cloudflareLogin(login)
    }

    // Read only the scalar layout written by doctl. Preserve every line outside
    // the default context, including named contexts and their refresh state.
    static func digitalOceanLogin(_ source: String) throws -> Import {
        let invalid = AuthorizationFailure("Unsupported doctl default context. Use doctl auth login to sign in again.")
        var lines = source.components(separatedBy: "\n")
        var access: String?
        var oauth: [String: String] = [:]
        var section = false, seenSection = false, inDefault = false, seenDefault = false
        var header: Int?
        var hasOther = false
        var removed = Set<Int>()
        for (i, line) in lines.enumerated() {
            let field = line.trimmingCharacters(in: .whitespaces)
            if field.isEmpty || field.hasPrefix("#") { continue }
            let indent = line.prefix(while: { $0 == " " }).count
            guard !line.contains("\t"), let colon = field.firstIndex(of: ":") else { throw invalid }
            let key = String(field[..<colon])
            var value = String(field[field.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if let q = value.first, q == "\"" || q == "'" {
                guard value.count > 1, value.last == q else { throw invalid }
                value = String(value.dropFirst().dropLast())
            }
            if indent == 0 {
                guard key.wholeMatch(of: /[a-z0-9-]+/) != nil else { throw invalid }
                section = key == "oauth-tokens"
                inDefault = false
                if section {
                    guard !seenSection, value.isEmpty || value == "{}" else { throw invalid }
                    seenSection = true
                    header = i
                } else if key == "access-token" {
                    guard access == nil, value.wholeMatch(of: /do[op]_v1_[a-zA-Z0-9_-]+/) != nil else { throw invalid }
                    access = value
                    removed.insert(i)
                }
            } else if section {
                if indent == 2 {
                    guard value.isEmpty, key.wholeMatch(of: /[a-z0-9._-]+/) != nil else { throw invalid }
                    inDefault = key == "default"
                    if inDefault {
                        guard !seenDefault else { throw invalid }
                        seenDefault = true
                        removed.insert(i)
                    } else { hasOther = true }
                } else if inDefault {
                    guard indent == 4, oauth.updateValue(value, forKey: key) == nil else { throw invalid }
                    removed.insert(i)
                } else if !hasOther { throw invalid }
            }
        }
        guard let access, access.hasPrefix("doo_") == seenDefault else { throw invalid }
        var session: [String: Any] = ["access_token": access]
        if seenDefault {
            let issuer = "https://cloud.digitalocean.com"
            let client = "2446a57f71830bf88511fa3e3920d471124084d06b8befc24a4e406eaaeac170"
            guard let header, oauth.count == 6, oauth["issuer"] == issuer, oauth["client-id"] == client,
                  oauth["token-endpoint"] == issuer + "/v1/oauth/token",
                  let refresh = oauth["refresh-token"], refresh.wholeMatch(of: /dor_v1_[a-zA-Z0-9_-]+/) != nil,
                  let scope = oauth["scope"], let expiry = oauth["expires-at"],
                  ISO8601DateFormatter().date(from: expiry) != nil else { throw invalid }
            session["oauth"] = ["Issuer": issuer, "ClientID": client, "TokenEndpoint": issuer + "/v1/oauth/token",
                                "RefreshToken": refresh, "Scope": scope, "ExpiresAt": expiry]
            if !hasOther { removed.insert(header) }
        }
        for index in removed.sorted(by: >) { lines.remove(at: index) }
        let value = try JSONSerialization.data(withJSONObject: session, options: [.sortedKeys])
        guard value.count <= 65536 else { throw invalid }
        return Import(value: value, cleaned: Data(lines.joined(separator: "\n").utf8), projects: nil, flyLoginTime: nil)
    }
}

extension CloudLoginMigration {
    struct PostHogProject {
        let item: String
        let key: String
        let metadata: Data
        let cleaned: Data
        let oauth: Bool

        init(_ source: String) throws {
            let invalid = AuthorizationFailure("Use hog auth login for shared, legacy or custom PostHog logins.")
            var root = try CloudLoginMigration.object(source)
            guard let hosts = root.removeValue(forKey: "logins") as? [String: [String: [String: Any]]],
                  hosts.count == 1, let (host, projects) = hosts.first,
                  ["https://us.posthog.com", "https://eu.posthog.com"].contains(host),
                  projects.count == 1, let (id, entry) = projects.first,
                  entry["host"] as? String == host, entry["projectId"] as? String == id,
                  entry["store"] as? String == "keychain",
                  Set(entry.keys).isSubset(of: ["host", "projectId", "type", "store", "loggedInAt", "loginId", "scopes", "expiresAt"]),
                  entry["loggedInAt"] == nil || entry["loggedInAt"] is NSNumber else { throw invalid }
            oauth = entry["type"] as? String == "oauth"
            if oauth {
                guard let login = entry["loginId"] as? String, !login.isEmpty,
                      entry["scopes"] is [String], entry["expiresAt"] is NSNumber else { throw invalid }
            } else if entry["type"] as? String != "personal_api_key" { throw invalid }
            item = host + "#" + id
            key = try CloudSessionContext(profile: String(host.dropFirst(8)) + "." + id).key(for: .hog)
            metadata = try JSONSerialization.data(withJSONObject: ["logins": hosts], options: [.sortedKeys])
            root["logins"] = [String: Any]()
            cleaned = try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys, .prettyPrinted])
        }

        func login(_ original: LocalLoginItem?) throws -> Import {
            let invalid = AuthorizationFailure("Couldn’t verify the PostHog project login. Use hog auth login.")
            guard let original else { throw invalid }
            let fields = try CloudLoginMigration.object(original.value)
            if oauth {
                guard fields.count == 2,
                      let access = fields["accessToken"] as? String, access.wholeMatch(of: /pha_[A-Za-z0-9_-]+/) != nil,
                      let refresh = fields["refreshToken"] as? String, refresh.wholeMatch(of: /phr_[A-Za-z0-9_-]+/) != nil else { throw invalid }
            } else {
                guard fields.count == 1, let api = fields["apiKey"] as? String,
                      api.wholeMatch(of: /phx_[A-Za-z0-9_-]+/) != nil else { throw invalid }
            }
            let value = try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
            guard value.count <= 65536 else { throw invalid }
            return Import(value: value, cleaned: cleaned, projects: metadata, flyLoginTime: nil)
        }
    }

    private static func subscriptions(_ profile: String, accounts: [[String: Any]]) throws -> Data {
        let invalid = AuthorizationFailure("Couldn’t match Azure subscriptions to the public cloud user cache.")
        let text = profile.hasPrefix("\u{feff}") ? String(profile.dropFirst()) : profile
        let root = text.isEmpty ? [:] : try object(text)
        guard let subscriptions = (root["subscriptions"] ?? []) as? [[String: Any]] else { throw invalid }
        var rows = [[String: Any]]()
        for subscription in subscriptions {
            guard subscription["environmentName"] as? String == "AzureCloud",
                  let user = subscription["user"] as? [String: Any], user["type"] as? String == "user",
                  let name = user["name"] as? String, let tenant = subscription["tenantId"] as? String,
                  accounts.contains(where: { ($0["username"] as? String)?.lowercased() == name.lowercased() && $0["realm"] as? String == tenant }),
                  subscription["id"] is String, subscription["isDefault"] is Bool else { throw invalid }
            var row = subscription.filter { ["id", "name", "state", "tenantId", "environmentName", "homeTenantId", "isDefault"].contains($0.key) }
            row["user"] = ["name": name, "type": "user"]
            rows.append(row)
        }
        // Mirror az login --allow-no-subscriptions for a single tenant.
        if rows.isEmpty {
            guard accounts.count == 1, let account = accounts.first,
                  let name = account["username"] as? String, !name.isEmpty,
                  let realm = account["realm"] as? String else { throw invalid }
            let tenant: String
            if realm == "organizations" {
                // MSAL can cache the authority alias instead of a tenant UUID.
                // Its home account ID stores client_info as uid.utid.
                guard let id = account["home_account_id"] as? String else { throw invalid }
                let parts = id.components(separatedBy: ".")
                guard parts.count == 2, parts.allSatisfy({ UUID(uuidString: $0) != nil }) else { throw invalid }
                tenant = parts[1]
            } else {
                guard UUID(uuidString: realm) != nil else { throw invalid }
                tenant = realm
            }
            rows.append(["name": "N/A(tenant level account)", "id": tenant, "tenantId": tenant, "state": "Enabled",
                         "isDefault": true, "environmentName": "AzureCloud", "user": ["name": name, "type": "user"]])
        }
        return try JSONSerialization.data(withJSONObject: ["subscriptions": rows], options: [.sortedKeys])
    }
}
