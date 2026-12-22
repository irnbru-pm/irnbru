import Foundation
import CryptoKit
import Security

public struct Catalog: Codable, Equatable, Sendable {
    public let digest: String
    public let version: String
    public let size: Int
    public let isotope: IsotopeRelease?
    public init(digest: String, version: String, size: Int, isotope: IsotopeRelease? = nil) {
        self.isotope = isotope
        self.digest = digest; self.version = version; self.size = size
    }
    public func validate(_ data: Data, requestedDigest: String) throws {
        guard Self.validDigest(digest), requestedDigest == digest, data.count == size, data.count <= 128 * 1024 * 1024,
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == digest else {
            throw InstallError.message("Package does not match this app's reviewed catalog.")
        }
    }
    public static func validDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    func matchesInstallDirectory(_ directory: String) -> Bool {
        Self.validDigest(digest) && (directory == digest || PreparedGeneration.isInstallDirectory(directory, version: version))
    }
    // The only generation published by stage two, before receipts existed.
    static let legacy = Catalog(digest: "5a9c82f828e0d301b6218817a4c43e0e1798316690d3a096c09444ee9aa01d03", version: "v2.103.3", size: 54586448)
    public static func verifySignature(at url: URL) throws {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let rule = "anchor apple generic and certificate leaf[subject.OU] = \"ZU76A67LGU\" and identifier \"dev.mxcl.irnbru.gh\""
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
    case conflict(Set<String>, String)
    case occupiedPath(String)
    case canceled
    public var errorDescription: String? {
        switch self {
        case .message(let text): return text
        case .conflict(_, let reason): return reason
        case .occupiedPath(let path): return "Existing unmanaged path: /opt/bru/\(path)"
        case .canceled: return "Installation canceled."
        }
    }
}
