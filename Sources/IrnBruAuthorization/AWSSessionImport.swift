import Foundation
import Darwin
import CryptoKit

/// A single user-selected session. Only the helper handles the file contents.
package enum AWSSessionImport {
    // AWS CLI's named-session filename convention. This is a selection hint,
    // never an authentication check or a path to open automatically.
    package static func filename(for profile: AWSSSOProfile) -> String {
        Insecure.SHA1.hash(data: Data(profile.sessionName.utf8))
            .map { String(format: "%02x", $0) }.joined() + ".json"
    }

    private struct Record: Decodable {
        let startUrl, region, accessToken, expiresAt: String
        let refreshToken, clientId, clientSecret, registrationExpiresAt: String?
    }

    static func validated(_ input: Data, for profile: AWSSSOProfile) throws -> AWSSSOSession {
        func date(_ text: String) -> Date? {
            let value = text.hasSuffix("UTC") ? String(text.dropLast(3)) + "Z" : text
            return (try? Date(value, strategy: .iso8601))
                ?? (try? Date(value, strategy: .iso8601.time(includingFractionalSeconds: true)))
        }
        func valid(_ value: String) -> Bool {
            !value.isEmpty && value.utf8.allSatisfy { (33...126).contains($0) }
        }
        // Expiry determines how the provider renews on first use, not whether
        // a well-formed session belongs to this profile.
        guard input.count <= 128 * 1024, let record = try? JSONDecoder().decode(Record.self, from: input),
              valid(record.accessToken), let expiration = date(record.expiresAt) else {
            throw AuthorizationFailure("This file isn’t a supported AWS SSO session. Check the file or deselect this session.")
        }
        guard record.startUrl == profile.startURL, record.region == profile.region else {
            throw AuthorizationFailure("This session’s AWS portal or region doesn’t match the selected profile.")
        }
        let refresh = record.refreshToken
        let client = record.clientId ?? ""
        let secret = record.clientSecret ?? ""
        let registration: Date
        if let text = record.registrationExpiresAt {
            guard let parsed = date(text) else {
                throw AuthorizationFailure("The AWS registration expiry date is invalid.")
            }
            registration = parsed
        } else {
            registration = .distantPast
        }
        if let refresh {
            guard valid(refresh), valid(client), valid(secret), record.registrationExpiresAt != nil else {
                throw AuthorizationFailure("This AWS session has incomplete refresh information. Check the file or deselect this session.")
            }
        }
        return AWSSSOSession(accessToken: record.accessToken, refreshToken: refresh, expiration: expiration,
                             clientId: client, clientSecret: secret, clientSecretExpiresAt: registration)
    }

    package static func migrate(selection: URL, profile: AWSSSOProfile, confirmCleanup: () -> Bool) throws -> Bool {
        let store = VaultStore.CredentialService.awsSSO.store
        return try migrate(selection: selection, profile: profile, insert: store.insertIfAbsent,
                           read: store.read, confirmCleanup: confirmCleanup)
    }

    static func migrate(selection: URL, profile: AWSSSOProfile,
                        insert: (Data, String) throws -> Void, read: (String) throws -> Data?,
                        confirmCleanup: () -> Bool) throws -> Bool {
        guard selection.isFileURL, selection.lastPathComponent == filename(for: profile) else {
            throw AuthorizationFailure("Select the file for this AWS session or deselect it to sign in on first use.")
        }
        let original = try AWSProfiles.read(selection.path)
        let session = try validated(Data(original.utf8), for: profile)
        let data = try JSONEncoder().encode(session)
        guard data.count <= 128 * 1024 else { throw AuthorizationFailure("Oversized AWS session.") }
        let key = profile.sessionKey
        try insert(data, key)
        func verify() throws {
            guard let stored = try read(key), try JSONDecoder().decode(AWSSSOSession.self, from: stored) == session else {
                throw AuthorizationFailure("Couldn’t verify a matching session in Keychain. Existing credentials were kept.")
            }
        }
        try verify()
        guard confirmCleanup() else { return false }
        try verify()
        guard try AWSProfiles.read(selection.path) == original else {
            throw AuthorizationFailure("The selected session changed. IrnBru kept the local file.")
        }
        guard unlink(selection.path) == 0 else {
            throw AuthorizationFailure("Session imported. Couldn’t remove the local file.")
        }
        return true
    }
}

extension AWSSessionImport {
    /// Clean up a duplicate client registration only after removing its selected
    /// session. Never infer that unrelated registrations are safe to delete.
    package static func audit(selection: URL, profile: AWSSSOProfile, removed: Bool,
                              confirmRegistration: () -> Bool) -> String? {
        guard removed else { return "The original AWS SSO session file was kept." }
        let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".aws/sso/cache")
        guard selection.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path else {
            return "Review the original AWS CLI cache separately. The selected file came from another folder."
        }
        let store = VaultStore.CredentialService.awsSSO.store
        return auditCache(directory: directory, profile: profile, read: store.read, confirmRegistration: confirmRegistration)
    }

    static func auditCache(directory: URL, profile: AWSSSOProfile, read: (String) throws -> Data?,
                           confirmRegistration: () -> Bool) -> String? {
        let incomplete = "Couldn’t verify AWS cache cleanup. Review ~/.aws/sso/cache."
        let retained = "An AWS client registration remains in ~/.aws/sso/cache."
        let fm = FileManager.default
        do {
            guard directory.resolvingSymlinksInPath().path == directory.path,
                  let data = try read(profile.sessionKey) else { return incomplete }
            let protected = try JSONDecoder().decode(AWSSSOSession.self, from: data)
            func inventory() throws -> [String] {
                try fm.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".json") }.sorted()
            }
            let files = try inventory()
            if files.contains(filename(for: profile)) { return "The original AWS SSO session file is still present." }
            guard !files.isEmpty else { return nil }
            guard files.count <= 128 else { return incomplete }
            var duplicate: (path: String, original: String)?
            var shared = false
            var snapshots: [String: SHA256.Digest] = [:]
            var otherSessions = false
            for file in files {
                let path = directory.appendingPathComponent(file).path
                let text = try AWSProfiles.read(path)
                snapshots[path] = SHA256.hash(data: Data(text.utf8))
                guard let fields = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return incomplete }
                let sameClient = !protected.clientId.isEmpty && fields["clientId"] as? String == protected.clientId
                if fields["accessToken"] != nil || fields["refreshToken"] != nil {
                    otherSessions = true
                    if sameClient { shared = true }
                    continue
                }
                guard fields["clientSecret"] != nil else { continue }
                let registrationFields: Set<String> = ["clientId", "clientSecret", "expiresAt", "registrationExpiresAt",
                    "clientSecretExpiresAt", "clientIdIssuedAt", "scopes", "grantTypes", "issuerUrl", "region",
                    "authorizationEndpoint", "tokenEndpoint"]
                guard sameClient, !protected.clientSecret.isEmpty,
                      fields["clientSecret"] as? String == protected.clientSecret,
                      Set(fields.keys).isSubset(of: registrationFields), duplicate == nil else { return retained }
                duplicate = (path, text)
            }
            if shared { return "Another cached AWS session uses this registration. Both were kept." }
            if let duplicate {
                guard confirmRegistration() else { return retained }
                for (path, digest) in snapshots {
                    guard try SHA256.hash(data: Data(AWSProfiles.read(path).utf8)) == digest else { return incomplete }
                }
                guard try read(profile.sessionKey) == data, try inventory() == files,
                      try AWSProfiles.read(duplicate.path) == duplicate.original,
                      unlink(duplicate.path) == 0, !fm.fileExists(atPath: duplicate.path) else { return incomplete }
            }
            return otherSessions ? "Other AWS SSO session files remain in ~/.aws/sso/cache." : nil
        } catch { return incomplete }
    }
}
