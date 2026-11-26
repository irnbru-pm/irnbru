import Foundation
import Security

public enum SecretGateProtection: String, Codable, CaseIterable, Hashable, Identifiable, Sendable {
    case noAccess
    case readOnly
    case readOnlyAndLocalWrites
    case readOnlyAndUpdates
    case fullExceptSecretDumps
    case fullIncludingSecretDumps
    // Denial-only value; never grants authority.
    case unknownOnly

    public var id: String { rawValue }

    public func normalized(forGateID gateID: String) -> Self {
        gateID == "brew" && self == .readOnly ? .readOnlyAndUpdates : self
    }

    public var title: String {
        switch self {
        case .unknownOnly: "Unknown only"
        case .noAccess: "Approval Required"
        case .readOnly: "Read Only"
        case .readOnlyAndLocalWrites: "Local Write"
        case .readOnlyAndUpdates: "Read & Update"
        case .fullExceptSecretDumps: "Write Access"
        case .fullIncludingSecretDumps: "Full Access"
        }
    }

    public var subtitle: String {
        switch self {
        case .unknownOnly: "Unclassified operations are denied"
        case .noAccess: "Every operation requires approval"
        case .readOnly: "Recognized read-only operations are automically authorized"
        case .readOnlyAndLocalWrites:
            "Recognized read-only and local-write operations are automically authorized"
        case .readOnlyAndUpdates:
            "Recognized read-only operations and `brew update` are automically authorized; installs and upgrades require approval"
        case .fullExceptSecretDumps:
            "Recognized read and write operations are automically authorized; sensitive secret operations require approval"
        case .fullIncludingSecretDumps:
            "Every recognized operation is automically authorized; unknown operations require approval"
        }
    }

    public func allows(_ classification: SecretGateRequestClassification) -> Bool {
        switch self {
        case .noAccess, .unknownOnly:
            false
        case .readOnly:
            classification == .readOnly
        case .readOnlyAndLocalWrites:
            classification == .readOnly || classification == .localWrite
        case .readOnlyAndUpdates:
            classification == .readOnly || classification == .update
        case .fullExceptSecretDumps:
            classification != .secretDump && classification != .unknown
        case .fullIncludingSecretDumps:
            classification != .unknown
        }
    }
}

public enum SecretGateRequestClassification: String, Codable, CaseIterable, Sendable {
    case readOnly
    case localWrite
    case update
    case mutating
    case secretDump
    case unknown
}

public enum LauncherRuntimeProtection: Codable, Equatable, Sendable {
    case protectedInstallation
    case hardened
    case hardenedWithLibraryValidationDisabled
    case hardenedRuntimeMissing
    case unsafeEntitlements([String])
    case missingRuntimeWithEntitlements([String])

    public var requiresException: Bool { self != .hardened && self != .protectedInstallation }

    public var secretGateAdmissionRequirement: LauncherRuntimeRequirement? {
        switch self {
        case .protectedInstallation:
            .protectedInstallation
        case .hardened:
            .hardened
        case .hardenedWithLibraryValidationDisabled:
            .hardenedAllowingLibraryValidationDisabled
        case .hardenedRuntimeMissing, .unsafeEntitlements, .missingRuntimeWithEntitlements:
            nil
        }
    }

    public var allowsSecretGateAccess: Bool { secretGateAdmissionRequirement != nil }

    public var exposureDescription: String {
        switch self {
        case .protectedInstallation:
            "Root-protected installation under /opt/bru"
        case .hardened:
            "Hardened Runtime"
        case .hardenedWithLibraryValidationDisabled:
            "Hardened Runtime; library validation disabled; third-party code can run inside the Target"
        case .hardenedRuntimeMissing:
            "Hardened Runtime not enabled; Secret may be exposed to debugging or process-memory inspection"
        case .missingRuntimeWithEntitlements(let entitlements):
            "Hardened Runtime not enabled; " + entitlements.joined(separator: ", ")
        case .unsafeEntitlements(let entitlements):
            "Hardened Runtime weakened by \(entitlements.joined(separator: ", ")); Secret may be exposed to injected or debugging code"
        }
    }
}

public enum LauncherRuntimeRequirement: String, Codable, Hashable, Sendable {
    case legacyUnchecked
    case protectedInstallation
    case hardened
    case hardenedAllowingLibraryValidationDisabled

    public var title: String {
        switch self {
        case .legacyUnchecked: "Legacy runtime policy"
        case .hardened: "Library validation enabled"
        case .hardenedAllowingLibraryValidationDisabled: "Library validation disabled"
        case .protectedInstallation: "Protected installation"
        }
    }

    public func allows(_ protection: LauncherRuntimeProtection) -> Bool {
        switch self {
        case .protectedInstallation:
            protection == .protectedInstallation
        case .legacyUnchecked:
            true
        case .hardened:
            protection == .hardened
        case .hardenedAllowingLibraryValidationDisabled:
            protection == .hardened || protection == .hardenedWithLibraryValidationDisabled
        }
    }
}

private let libraryValidationEntitlement = "com.apple.security.cs.disable-library-validation"

private let blockedLauncherRuntimeEntitlements: Set<String> = [
    "com.apple.security.cs.allow-dyld-environment-variables",
    "com.apple.security.cs.disable-executable-page-protection",
    "com.apple.security.get-task-allow",
]

public func launcherRuntimeProtection(
    signatureFlags: UInt32,
    enabledEntitlements: Set<String>
) -> LauncherRuntimeProtection {
    guard signatureFlags & SecCodeSignatureFlags.runtime.rawValue != 0 else {
        let risks = enabledEntitlements.intersection(blockedLauncherRuntimeEntitlements.union([libraryValidationEntitlement]))
        return risks.isEmpty ? .hardenedRuntimeMissing : .missingRuntimeWithEntitlements(risks.sorted())
    }
    let blocked = enabledEntitlements.intersection(blockedLauncherRuntimeEntitlements)
    if !blocked.isEmpty {
        let relevant = blocked.union(
            enabledEntitlements.contains(libraryValidationEntitlement)
                ? [libraryValidationEntitlement]
                : []
        )
        return .unsafeEntitlements(relevant.sorted())
    }
    return enabledEntitlements.contains(libraryValidationEntitlement)
        ? .hardenedWithLibraryValidationDisabled
        : .hardened
}

public func launcherRuntimeProtection(
    signingInformation: [CFString: Any]
) -> LauncherRuntimeProtection {
    let liveStatus = signingInformation[kSecCodeInfoStatus] as? NSNumber
    let signatureFlags = liveStatus
        ?? (signingInformation[kSecCodeInfoFlags] as? NSNumber)
    let isPlatformCode = signingInformation[kSecCodeInfoPlatformIdentifier] is NSNumber
        || (liveStatus?.uint32Value ?? 0) & SecCodeStatus.platform.rawValue != 0
    let entitlements = signingInformation[kSecCodeInfoEntitlementsDict] as? [String: Any] ?? [:]
    let enabledEntitlements = Set(entitlements.compactMap { key, value in
        (value as? NSNumber)?.boolValue == true ? key : nil
    })
    return launcherRuntimeProtection(
        signatureFlags: (signatureFlags?.uint32Value ?? 0) |
            (isPlatformCode
                ? SecCodeSignatureFlags.runtime.rawValue
                : 0),
        enabledEntitlements: enabledEntitlements
    )
}

