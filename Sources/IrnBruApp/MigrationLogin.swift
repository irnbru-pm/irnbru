import Foundation
import IrnBruAuthorization
import IrnBruInstallation
import SQLite3

/// Local evidence only. Never launch a discovered executable or ask Keychain for secrets.
struct MigrationLogin {
    var home = NSHomeDirectory()
    var environment = ProcessInfo.processInfo.environment
    private var config: String { environment["XDG_CONFIG_HOME"] ?? home + "/.config" }

    func ssoSignIns() -> [AWSProfiles.SignIn] {
        let path = environment["AWS_CONFIG_FILE"] ?? home + "/.aws/config"
        guard let config = try? AWSProfiles.read(path),
              let profiles = try? AWSProfiles(config: config, credentials: "") else { return [] }
        return profiles.ssoSignIns
    }

    func canImport(_ package: ManagedPackage) -> Bool {
        switch package {
        case .aws:
            // SSO and console caches are login evidence only. The importer uses
            // the standard profile files and accepts long-lived key pairs.
            guard environment["AWS_SHARED_CREDENTIALS_FILE"] == nil, environment["AWS_CONFIG_FILE"] == nil,
                  let profiles = try? AWSProfiles.load(directory: home + "/.aws") else { return false }
            return profiles.rows(stored: []).contains { $0.importDigest != nil }
        case .gcloud:
            guard environment["CLOUDSDK_CONFIG"] == nil, environment["XDG_CONFIG_HOME"] == nil else { return false }
            return contains(package)
        case .gh: return contains(package)
        default: return false
        }
    }

    func contains(_ package: ManagedPackage) -> Bool {
        switch package {
        case .gh:
            let folder = environment["GH_CONFIG_DIR"] ?? config + "/gh"
            return matches(folder + "/hosts.yml", #"(?m)^\h*(?:user|oauth_token):\h*["']?[\w-]+"#)
        case .aws:
            let path = environment["AWS_SHARED_CREDENTIALS_FILE"] ?? home + "/.aws/credentials"
            return matches(path, #"(?im)^\h*aws_secret_access_key\h*=\h*[\w/+]+"#)
                || matches(environment["AWS_CONFIG_FILE"] ?? home + "/.aws/config", #"(?im)^\h*aws_secret_access_key\h*=\h*[\w/+]+"#)
                || profiles(home + "/.aws/sso/cache", keys: ["accessToken", "refreshToken"])
                || profiles(home + "/.aws/login/cache", keys: ["refreshToken"])
        case .gcloud:
            let folder = environment["CLOUDSDK_CONFIG"] ?? config + "/gcloud"
            return hasGoogleAccount(folder + "/credentials.db")
        case .az:
            let folder = environment["AZURE_CONFIG_DIR"] ?? home + "/.azure"
            return json(folder + "/azureProfile.json", keys: ["name"], under: "subscriptions")
        case .cf:
            return [home + "/Library/Preferences/cloudflare", config + "/cloudflare", home + "/.cloudflare"]
                .contains { profiles($0 + "/config", keys: ["accessToken", "refreshToken", "apiToken"]) }
        case .firebase:
            return json(config + "/configstore/firebase-tools.json", keys: ["refresh_token", "access_token"], under: "tokens")
        case .fly:
            return matches(home + "/.fly/config.yml", #"(?im)^\h*access_token:\h*["']?[\w-]+"#)
        case .railway:
            return json(home + "/.railway/config.json", keys: ["token", "accessToken", "refreshToken"], under: "user")
        case .hog:
            return json(home + "/Library/Application Support/hog/credentials.json", keys: ["apiKey", "accessToken"])
        case .supabase:
            let folder = environment["SUPABASE_HOME"] ?? home + "/.supabase"
            return matches(folder + "/access-token", #"^\h*sbp_\w+"#)
        case .vercel:
            return [home + "/Library/Application Support/com.vercel.cli", config + "/com.vercel.cli", home + "/.vercel"]
                .contains { json($0 + "/auth.json", keys: ["token"]) }
        case .doctl:
            return [environment["DIGITALOCEAN_CONFIG"], config + "/doctl/config.yaml", home + "/Library/Application Support/doctl/config.yaml"]
                .compactMap { $0 }.contains { matches($0, #"(?m)^\h*access-token:\h*["']?[\w-]+"#) }
        case .jq, .keyring: return false
        }
    }

    private func matches(_ path: String, _ pattern: String) -> Bool {
        guard let text = try? AWSProfiles.read(path) else { return false }
        return text.range(of: pattern, options: .regularExpression) != nil
    }

    private func profiles(_ folder: String, keys: Set<String>) -> Bool {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        return files.prefix(128).contains { $0.hasSuffix(".json") && json(folder + "/" + $0, keys: keys) }
    }

    private func json(_ path: String, keys: Set<String>, under field: String? = nil) -> Bool {
        guard let text = try? AWSProfiles.read(path), !text.isEmpty,
              let root = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return false }
        func containsValue(_ value: Any) -> Bool {
            if let list = value as? [Any] { return list.contains(where: containsValue) }
            guard let object = value as? [String: Any] else { return false }
            return object.contains { key, item in
                if let string = item as? String { return keys.contains(key) && !string.isEmpty }
                return containsValue(item)
            }
        }
        if let field { return root[field].map(containsValue) ?? false }
        return containsValue(root)
    }

    private func hasGoogleAccount(_ path: String) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_mode & 0o022 == 0 else { return false }
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        guard sqlite3_open_v2(path, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK else { return false }
        guard sqlite3_set_authorizer(database, { _, action, _, _, _, _ in
            switch action {
            case SQLITE_SELECT, SQLITE_READ, SQLITE_FUNCTION: SQLITE_OK
            default: SQLITE_DENY
            }
        }, nil) == SQLITE_OK else { return false }
        var query: OpaquePointer?
        defer { sqlite3_finalize(query) }
        guard sqlite3_prepare_v2(database, "SELECT 1 FROM credentials WHERE length(value) > 0 LIMIT 1", -1, &query, nil) == SQLITE_OK else { return false }
        return sqlite3_step(query) == SQLITE_ROW
    }
}
