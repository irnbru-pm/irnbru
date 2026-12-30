import Foundation
import Security

/// A legacy item can be copied silently when its access control permits it.
/// Ask macOS only after it reports that interaction is required.
enum LegacyKeychainRead {
    static func password(service: String, account: String, executable: String = "/usr/bin/security") throws -> String {
        guard let value = try passwordIfPresent(service: service, account: account, executable: executable) else {
            throw AuthorizationFailure("Couldn’t read the original CLI Keychain item with macOS security.")
        }
        return value
    }

    static func passwordIfPresent(service: String, account: String, executable: String = "/usr/bin/security") throws -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["find-generic-password", "-s", service, "-a", account, "-w"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationStatus == 44 { return nil } // errSecItemNotFound
        guard process.terminationStatus == 0, data.count <= 65536,
              let value = String(data: data, encoding: .utf8) else {
            throw AuthorizationFailure("Couldn’t read the original CLI Keychain item with macOS security.")
        }
        return value.trimmingCharacters(in: .newlines)
    }

    static func deletePassword(service: String, account: String, executable: String = "/usr/bin/security") throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["delete-generic-password", "-s", service, "-a", account]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw AuthorizationFailure("Couldn’t remove the original CLI Keychain item.")
        }
    }

    static func item(_ query: [String: Any], result: inout CFTypeRef?) -> OSStatus {
        var silent = query
        silent[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        let status = SecItemCopyMatching(silent as CFDictionary, &result)
        guard status == errSecInteractionNotAllowed else { return status }
        result = nil
        return SecItemCopyMatching(query as CFDictionary, &result)
    }
}
