import Foundation
import CryptoKit
import Security

public struct Catalog: Sendable {
    public let digest: String
    public let version: String
    public let size: Int
    public init(digest: String, version: String, size: Int) {
        self.digest = digest; self.version = version; self.size = size
    }
    public func validate(_ data: Data, requestedDigest: String) throws {
        guard requestedDigest == digest, data.count == size, data.count <= 128 * 1024 * 1024,
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == digest else {
            throw InstallError.message("Package does not match this app's reviewed catalog.")
        }
    }
    public static func verifySignature(at url: URL) throws {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let rule = "anchor apple generic and certificate leaf[subject.OU] = \"ZU76A67LGU\" and identifier \"com.automicvault.av5.gh\""
        guard SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
              SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess,
              let code, let requirement,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures), requirement) == errSecSuccess else {
            throw InstallError.message("The gh code signature is invalid.")
        }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let values = info as? [String: Any],
              let flags = values[kSecCodeInfoFlags as String] as? UInt32,
              flags & 0x10000 != 0,
              (values[kSecCodeInfoEntitlementsDict as String] as? [String: Any] ?? [:]).isEmpty else {
            throw InstallError.message("The gh runtime protections do not match the catalog.")
        }
    }
}

public enum InstallError: Error, LocalizedError {
    case message(String)
    public var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}
