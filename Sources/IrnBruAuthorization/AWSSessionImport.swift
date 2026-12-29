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
