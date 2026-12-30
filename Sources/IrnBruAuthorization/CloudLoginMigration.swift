import CryptoKit
import Darwin
import Foundation

/// The helper derives both source and destination from the approved tool.
package enum CloudLoginMigration: String {
    case fly, railway, firebase, vercel, supabase, az, doctl, cf, hog

    private var service: VaultStore.CredentialService {
        switch self {
        case .az: .az
        case .doctl: .doctl
        case .cf: .cf
        case .hog: .hog
        case .fly: .fly
        case .railway: .railway
        case .firebase: .firebase
        case .vercel: .vercel
        case .supabase: .supabase
        }
    }

    var sourcePath: String {
        switch self {
        case .az: "/.azure/msal_token_cache.json"
        case .doctl: "/Library/Application Support/doctl/config.yaml"
        case .cf: "/Library/Preferences/cloudflare/config/default.json"
        case .hog: "/Library/Application Support/hog/settings.json"
        case .fly: "/.fly/config.yml"
        case .railway: "/.railway/config.json"
        case .firebase: "/.config/configstore/firebase-tools.json"
        case .vercel: "/Library/Application Support/com.vercel.cli/auth.json"
        case .supabase: "/.supabase/access-token"
        }
    }

    func account(home: String) throws -> String {
        switch self {
        case .az: return try CloudSessionContext(profile: "AzureCloud").key(for: .az)
        case .doctl: return try CloudSessionContext(profile: "default").key(for: .doctl)
        case .cf: return CloudflareContext(profile: "default", account: "", zone: "", operation: "").key
        case .hog: throw AuthorizationFailure("Select a PostHog Cloud project.")
        case .fly: return FlyContext(app: nil, command: nil).key
        case .railway: return try CloudSessionContext(profile: "default").key(for: .railway)
        case .firebase: return try CloudSessionContext(profile: "default").key(for: .firebase)
        case .supabase: return try CloudSessionContext(profile: "supabase").key(for: .supabase)
        case .vercel:
            // Match @vercel/cli-auth's directory-specific getKeyringAccount.
            let digest = SHA256.hash(data: Data((home + sourcePath).utf8))
            let profile = "cli-" + digest.prefix(8).map { String(format: "%02x", $0) }.joined()
            return try CloudSessionContext(profile: profile).key(for: .vercel)
        }
    }

    struct Import {
        let value: Data
        let cleaned: Data
        let projects: Data?
        let flyLoginTime: String?
    }

    static func flyLogin(_ source: String) throws -> Import {
        let invalid = AuthorizationFailure("Unsupported Fly login. Check ~/.fly/config.yml or sign in again.")
        var token: String?
        var loginTime: String?
        var kept = [String]()
        // Accept only the top-level scalars emitted by flyctl.
        for line in source.components(separatedBy: "\n") {
            let field = line.trimmingCharacters(in: .whitespacesAndNewlines)
            // Fly checks the original login age separately from the Keychain token.
            // Never reset the 30-day clock or copy arbitrary stock YAML into the worker.
            if !field.hasPrefix("#"), field.lowercased().contains("last_login") {
                guard loginTime == nil, line.hasPrefix("last_login:") else { throw invalid }
                let stamp = field.dropFirst("last_login:".count).trimmingCharacters(in: .whitespaces)
                guard stamp.wholeMatch(of: #/[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]{1,9})?(?:Z|[+-][0-9]{2}:[0-9]{2})/#) != nil,
                      let date = try? Date(stamp, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: stamp.contains("."))),
                      date <= Date() else { throw invalid }
                loginTime = stamp
            }
            if field.hasPrefix("#") || !field.lowercased().contains("access_token") {
                kept.append(line)
                continue
            }
            guard token == nil, line.hasPrefix("access_token:") else { throw invalid }
            var value = String(field.dropFirst("access_token:".count)).trimmingCharacters(in: .whitespaces)
            if let quote = value.first, quote == "'" || quote == "\"" {
                guard value.count > 2, value.last == quote else { throw invalid }
                value = String(value.dropFirst().dropLast())
            }
            guard !["null", "true", "false"].contains(value.lowercased()),
                  value.wholeMatch(of: #/[a-zA-Z0-9_][a-zA-Z0-9_ +/.,:=-]*/#) != nil else { throw invalid }
            try FlyContext.validateToken(value)
            token = value
        }
        guard let token else { throw invalid }
        guard let loginTime else {
            throw AuthorizationFailure("Fly has no saved login time. Sign in again with fly auth login.")
        }
        return Import(value: Data(token.utf8), cleaned: Data(kept.joined(separator: "\n").utf8), projects: nil, flyLoginTime: loginTime)
    }

    static func object(_ source: String) throws -> [String: Any] {
        let invalid = AuthorizationFailure("Ambiguous or invalid login file.")
        guard let root = try? JSONSerialization.jsonObject(with: Data(source.utf8)) as? [String: Any] else { throw invalid }
        // Foundation collapses duplicate keys. Count object members in the input
        // before rewriting anything, including escaped keys and nested objects.
        func members(_ object: Any) -> Int {
            if let dict = object as? [String: Any] { return dict.values.reduce(dict.count) { $0 + members($1) } }
            if let array = object as? [Any] { return array.reduce(0) { $0 + members($1) } }
            return 0
        }
        let strings = source.matches(of: #/"(?:[^"\\]|\\.)*"\s*(:)?/#)
        guard strings.lazy.filter({ $0.1 != nil }).count == members(root) else { throw invalid }
        return root
    }

    private struct User: Codable {
        let id, token, accessToken, refreshToken: String?
        let tokenExpiresAt: Int64?
    }

    static func railwayLogin(_ source: String) throws -> Import {
        let invalid = AuthorizationFailure("Incomplete or unsupported Railway login. Review the production account or sign in again.")
        guard var root = try? object(source),
              let fields = root["user"] as? [String: Any],
              Set(fields.keys).isSubset(of: ["id", "token", "accessToken", "refreshToken", "tokenExpiresAt"]) else { throw invalid }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let raw = try JSONSerialization.data(withJSONObject: fields)
        guard let user = try? JSONDecoder().decode(User.self, from: raw) else { throw invalid }
        func valid(_ token: String?) -> Bool {
            guard let token, !token.isEmpty, token != "@av" else { return false }
            return token.utf8.allSatisfy { (33...126).contains($0) }
        }
        let legacy = valid(user.token) && user.accessToken == nil && user.refreshToken == nil && user.tokenExpiresAt == nil
        let oauth = user.token == nil && valid(user.accessToken) && valid(user.refreshToken)
        guard legacy || oauth else { throw invalid }
        let value = try encoder.encode(user)
        guard value.count <= 65536 else { throw invalid }
        root["user"] = fields.filter { $0.key == "id" }
        let cleaned = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        // Only project links belong in the isolated CLI preferences. Never copy
        // executable settings (editor), arbitrary config keys or login material.
        var projects: Data?
        if let links = root["projects"] as? [String: Any], !links.isEmpty {
            struct Link: Codable {
                let projectPath, project: String
                let name, environment, environmentName, service: String?
            }
            struct Preferences: Encodable {
                let projects: [String: Link]
                let user = [String: String]()
            }
            let input = try JSONSerialization.data(withJSONObject: links)
            guard let decoded = try? JSONDecoder().decode([String: Link].self, from: input),
                  decoded.allSatisfy({ $0.key == $0.value.projectPath && $0.key.hasPrefix("/") }) else { throw invalid }
            projects = try encoder.encode(Preferences(projects: decoded))
        }
        return Import(value: value, cleaned: cleaned, projects: projects, flyLoginTime: nil)
    }

    package static func postHogProject(home: String) throws -> String {
        try PostHogProject(AWSProfiles.read(home + Self.hog.sourcePath, strictCacheFile: true)).item
    }

    package func migrate(reviewedProject: String? = nil, didSave: () -> Void, confirmCleanup: () -> Bool) throws -> String? {
        let store = service.store
        return try migrate(home: NSHomeDirectory(), reviewedProject: reviewedProject, insert: store.insertIfAbsent, read: store.read,
                           didSave: didSave, confirmCleanup: confirmCleanup)
    }

    func migrate(home: String, reviewedProject: String? = nil, insert: (Data, String) throws -> Void, read: (String) throws -> Data?,
                 didSave: () -> Void, confirmCleanup: () -> Bool,
                 items: () throws -> [LocalLoginItem] = LocalLoginItem.supabase,
                 projectItem: (String) throws -> LocalLoginItem? = { try LocalLoginItem.load(service: "com.posthog.hog", account: $0) },
                 remove: (LocalLoginItem) throws -> Void = LocalLoginItem.remove,
                 cfKey: () throws -> String? = { try LegacyKeychainRead.passwordIfPresent(service: "cloudflare", account: "default") },
                 removeCfKey: () throws -> Void = { try LegacyKeychainRead.deletePassword(service: "cloudflare", account: "default") }) throws -> String? {
        let encrypted = self == .cf && FileManager.default.fileExists(atPath: home + sourcePath.replacingOccurrences(of: ".json", with: ".enc"))
        let path = home + (encrypted ? sourcePath.replacingOccurrences(of: ".json", with: ".enc") : sourcePath)
        if encrypted && FileManager.default.fileExists(atPath: home + sourcePath) {
            throw AuthorizationFailure("Cloudflare has both encrypted and plaintext default profiles. Review them before importing.")
        }
        let original = try AWSProfiles.read(path, strictCacheFile: true)
        let originalCfKey = encrypted ? try cfKey() : nil
        let originals = self == .supabase ? try items() : []
        let project = self == .hog ? try PostHogProject(original) : nil
        guard project?.item == reviewedProject else { throw AuthorizationFailure("PostHog project changed. Review it again.") }
        let item = try project.flatMap { try projectItem($0.item) }
        let login = switch self {
        case .az: try Self.azureLogin(original, profile: AWSProfiles.read(home + "/.azure/azureProfile.json", strictCacheFile: true))
        case .doctl: try Self.digitalOceanLogin(original)
        case .cf:
            if encrypted {
                if let originalCfKey { try Self.cloudflareEncryptedLogin(original, keyEnvelope: originalCfKey) }
                else { throw AuthorizationFailure("Cloudflare’s default Keychain key is missing.") }
            } else { try Self.cloudflareLogin(original) }
        case .hog:
            if let project { try project.login(item) }
            else { throw AuthorizationFailure("Missing PostHog project.") }
        case .fly: try Self.flyLogin(original)
        case .railway: try Self.railwayLogin(original)
        case .firebase: try Self.firebaseLogin(original)
        case .vercel: try Self.vercelLogin(original)
        case .supabase: try Self.supabaseLogin(original, originals)
        }
        let account = try project?.key ?? account(home: home)
        func verify() throws {
            guard let stored = try read(account) else { throw AuthorizationFailure("Unable to verify the protected login.") }
            if stored == login.value { return }
            if self != .fly,
               let existing = try? JSONSerialization.jsonObject(with: stored) as? NSDictionary,
               existing == (try JSONSerialization.jsonObject(with: login.value) as? NSDictionary) { return }
            throw AuthorizationFailure("IrnBru has a different login. The original was kept.")
        }
        func checkFlyTime(create: Bool) throws {
            guard let stamp = login.flyLoginTime else { return }
            let directory = URL(fileURLWithPath: home).appendingPathComponent(".fly/irnbru")
            let config = directory.appendingPathComponent("config.yml").path
            let metadata = Data("last_login: \(stamp)\n".utf8)
            if create {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                let fd = open(config, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW_ANY, 0o600)
                if fd >= 0 {
                    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                    try handle.write(contentsOf: metadata)
                    try handle.close()
                } else if errno != EEXIST { throw CocoaError(.fileWriteNoPermission) }
            }
            guard try Data(AWSProfiles.read(config, strictCacheFile: true).utf8) == metadata else {
                throw AuthorizationFailure("Fly login time could not be verified.")
            }
        }
        try insert(login.value, account)
        try verify()
        didSave()
        do { try checkFlyTime(create: true) }
        catch { return "Couldn’t verify the Fly login time. The original was kept. Sign in again with fly auth login." }
        var warnings = [String]()
        var requiredMetadata: (String, Data)?
        func verifyMetadata(_ path: String, _ value: Data) throws {
            guard try Self.object(AWSProfiles.read(path, strictCacheFile: true)) as NSDictionary
                        == JSONSerialization.jsonObject(with: value) as? NSDictionary else {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
        if let projects = login.projects {
            let relative: String
            switch self {
            case .az: relative = ".azure-irnbru/azureProfile.json"
            case .hog: relative = "Library/Application Support/hog-irnbru/settings.json"
            case .firebase: relative = ".config/configstore/firebase-tools-irnbru.json"
            case .railway: relative = ".railway-irnbru/config.json"
            default: throw AuthorizationFailure("Unexpected project metadata.")
            }
            let file = URL(fileURLWithPath: home).appendingPathComponent(relative)
            let dir = file.deletingLastPathComponent()
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW_ANY, 0o600)
                if fd >= 0 {
                    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                    try handle.write(contentsOf: projects)
                    try handle.close()
                } else if errno != EEXIST { throw CocoaError(.fileWriteNoPermission) }
                try verifyMetadata(file.path, projects)
                if self == .az || self == .hog { requiredMetadata = (file.path, projects) }
            } catch {
                if self == .az || self == .hog { return "Couldn’t verify managed account settings. The original login was kept." }
                warnings.append("Check your project settings. IrnBru kept the existing preferences.")
            }
        }
        if confirmCleanup() {
            var postHogCleanupStage = "verification"
            do {
                try verify()
                try checkFlyTime(create: false)
                if let (path, data) = requiredMetadata { try verifyMetadata(path, data) }
                if let project, let item {
                    guard try projectItem(project.item) == item,
                          try AWSProfiles.read(path, strictCacheFile: true).utf8.elementsEqual(original.utf8) else {
                        return "PostHog settings changed. The original login was kept."
                    }
                    postHogCleanupStage = "Keychain removal"
                    try remove(item)
                    guard try projectItem(project.item) == nil else { return "Review the original PostHog Keychain entry." }
                    postHogCleanupStage = "settings cleanup"
                }
                if self == .supabase {
                    guard try items() == originals,
                          try AWSProfiles.read(path, strictCacheFile: true).utf8.elementsEqual(original.utf8) else {
                        return "Supabase credentials changed. The originals were kept."
                    }
                    for item in originals { try remove(item) }
                    if !original.isEmpty {
                        guard try AWSProfiles.read(path, strictCacheFile: true).utf8.elementsEqual(original.utf8),
                              unlink(path) == 0 else { return "Check the original Supabase token file." }
                    }
                    guard try items().isEmpty, try AWSProfiles.read(path, strictCacheFile: true).isEmpty else {
                        return "Check the original Supabase login. Local credentials remain."
                    }
                    return nil
                }
                if encrypted {
                    guard try cfKey() == originalCfKey,
                          try AWSProfiles.read(path, strictCacheFile: true) == original else {
                        return "Cloudflare’s encrypted profile changed. The original was kept."
                    }
                    guard unlink(path) == 0 else { throw CocoaError(.fileWriteUnknown) }
                    try removeCfKey()
                    guard try cfKey() == nil else { return "Review the original Cloudflare Keychain key." }
                    return nil
                }
                // Stage only sanitized data, with private permissions even under a permissive umask.
                let temporary = path + "." + UUID().uuidString
                let fd = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW_ANY, 0o600)
                guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
                let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                defer { unlink(temporary) }
                try handle.write(contentsOf: login.cleaned)
                try handle.close()
                guard try AWSProfiles.read(path, strictCacheFile: true).utf8.elementsEqual(original.utf8) else {
                    return "The original configuration changed. Review it before removing credentials."
                }
                guard rename(temporary, path) == 0 else { throw CocoaError(.fileWriteUnknown) }
                guard try Data(AWSProfiles.read(path, strictCacheFile: true).utf8) == login.cleaned else {
                    return "Couldn’t verify local cleanup. Review the original configuration."
                }
            } catch {
                if self == .hog {
                    warnings.append("PostHog \(postHogCleanupStage) failed. Review the original Keychain entry and settings.")
                } else {
                    warnings.append("Couldn’t safely remove the original login. Review the stock configuration.")
                }
            }
        }
        return warnings.isEmpty ? nil : warnings.joined(separator: " ")
    }
}
