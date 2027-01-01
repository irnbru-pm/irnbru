import CryptoKit
import Foundation
import Security

/// Identify the signed payload, independent of the CMS envelope and HTTP ETag.
struct CatalogRevision: Equatable, Sendable {
    let issued: Int
    let digest: Data

    init(_ catalog: ReviewedCatalog) {
        issued = catalog.issued
        digest = Data(SHA256.hash(data: catalog.payload))
    }

    init(issued: Int, digest: Data) throws {
        guard issued > 0, digest.count == SHA256.byteCount else { throw CatalogStorageError.invalid }
        self.issued = issued
        self.digest = digest
    }

    func check(against previous: Self?) throws {
        guard let previous else { return }
        guard issued > previous.issued || self == previous else { throw ReviewedCatalog.Failure.rollback }
    }
}

protocol CatalogRevisionStore: Sendable {
    func read() throws -> CatalogRevision?
    func replace(_ previous: CatalogRevision?, with revision: CatalogRevision) throws
}

private enum CatalogStorageError: LocalizedError {
    case invalid
    case keychain(OSStatus)

    var errorDescription: String? {
        switch self {
        case .invalid: "Invalid saved IrnBru catalog revision."
        case .keychain(let status): "Could not verify or save the IrnBru catalog revision in Keychain (\(status))."
        }
    }
}

/// One local record per user, independent of credential sync and usable after login.
struct CatalogRevisionKeychain: CatalogRevisionStore {
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecUseDataProtectionKeychain as String: true,
         kSecAttrAccessGroup as String: Identity.team + "." + Identity.helper,
         kSecAttrService as String: Identity.helper + ".reviewed-catalog",
         kSecAttrAccount as String: "core-pins",
         kSecAttrSynchronizable as String: false]
    }

    func read() throws -> CatalogRevision? {
        var request = query
        request[kSecReturnAttributes as String] = true
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw CatalogStorageError.keychain(status) }
        guard let item = result as? [String: Any],
              let stamp = item[kSecAttrGeneric as String] as? Data,
              let issued = Int(String(decoding: stamp, as: UTF8.self)), stamp == Data(String(issued).utf8),
              let digest = item[kSecValueData as String] as? Data else { throw CatalogStorageError.invalid }
        return try CatalogRevision(issued: issued, digest: digest)
    }

    func replace(_ previous: CatalogRevision?, with revision: CatalogRevision) throws {
        var request = query
        let values = [kSecAttrGeneric as String: Data(String(revision.issued).utf8),
                      kSecValueData as String: revision.digest]
        let status: OSStatus
        if let previous {
            // A helper still exiting must never overwrite a newer helper's update.
            request[kSecAttrGeneric as String] = Data(String(previous.issued).utf8)
            status = SecItemUpdate(request as CFDictionary, values as CFDictionary)
        } else {
            request[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            request.merge(values) { _, new in new }
            status = SecItemAdd(request as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw CatalogStorageError.keychain(status) }
    }
}
