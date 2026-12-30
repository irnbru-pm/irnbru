import Foundation
import Security

/// A legacy item can be copied silently when its access control permits it.
/// Ask macOS only after it reports that interaction is required.
enum LegacyKeychainRead {
    static func item(_ query: [String: Any], result: inout CFTypeRef?) -> OSStatus {
        var silent = query
        silent[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        let status = SecItemCopyMatching(silent as CFDictionary, &result)
        guard status == errSecInteractionNotAllowed else { return status }
        result = nil
        return SecItemCopyMatching(query as CFDictionary, &result)
    }
}
