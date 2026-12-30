import Foundation

@objc public enum CredentialMigrationResult: Int, Sendable, Codable { case failed, kept, removed, signInOnFirstUse }

package struct CredentialBatch: Codable, Sendable {
    package struct Item: Codable, Hashable, Sendable {
        package let tool: String
        package let profile: String?

        package init(tool: String, profile: String? = nil) {
            self.tool = tool
            self.profile = profile
        }
    }

    package let items: [Item]
    package let removeOriginals: Bool

    package init(items: [Item], removeOriginals: Bool) {
        self.items = items
        self.removeOriginals = removeOriginals
    }

    package struct Outcome: Codable, Sendable {
        package let result: CredentialMigrationResult
        package let warning: String?
        package let error: String?

        package init(_ result: CredentialMigrationResult, warning: String? = nil, error: String? = nil) {
            self.result = result
            self.warning = warning
            self.error = error
        }
    }
}

public enum Identity {
    public static let app = "dev.mxcl.irnbru"
    public static let helper = "dev.mxcl.irnbru.helper"
    public static let service = "dev.mxcl.irnbru.engine"
    public static let checkForUpdatesURL = URL(string: "irnbru://check-for-updates")!
    public static let team = "ZU76A67LGU"

    public static func requirement(for identifier: String) -> String {
        precondition([app, helper].contains(identifier))
        return "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\" and identifier \"\(identifier)\" and ! entitlement[\"com.apple.security.get-task-allow\"] exists"
    }
}

public enum PackageUpgrade: Codable, Sendable, Equatable {
    case bottle(String)
    case tool(String, candidate: String, replacing: String)
}

@objc public protocol EngineService {
    func confirmHelperQuit(reply: @escaping @Sendable (Bool) -> Void)
    func upgradePackages(_ request: Data, reply: @escaping @Sendable (String?, String?) -> Void)
    func packageSnapshot(refresh: Bool, reply: @escaping @Sendable (Data?, String?) -> Void)
    func checkBottleUpdates(reply: @escaping @Sendable (Data?, String?) -> Void)
    func installBottleWithProgress(_ name: String, reply: @escaping @Sendable (String?, String?) -> Void)
    // Reply with the original names confirmed installed, including partial successes.
    func migrateHomebrewPackages(_ names: String, reply: @escaping @Sendable (String?, String?) -> Void)
    func installBottle(_ name: String, reply: @escaping @Sendable (String?, String?) -> Void)
    func uninstallPackages(_ names: String, reply: @escaping @Sendable (String?, String?) -> Void)
    func upgradeBottle(_ name: String, allowRunning: Bool, reply: @escaping @Sendable (String?, String?) -> Void)
    func keepPackageListed(_ name: String, reply: @escaping @Sendable (String?, String?) -> Void)
    func formulaServices(reply: @escaping @Sendable (Data?, String?) -> Void)
    func changeFormulaService(_ name: String, action: String, reply: @escaping @Sendable (String?, String?) -> Void)
    func bottleInventory(reply: @escaping @Sendable (Data?, String?) -> Void)
    func packageInstallationState(_ package: String, reply: @escaping @Sendable (Data?, String?) -> Void)
    func installPackage(_ package: String, candidate: String, reply: @escaping @Sendable (String?, String?) -> Void)
    func jqInstallationState(reply: @escaping @Sendable (Data?, String?) -> Void)
    func installJQ(candidate: String, reply: @escaping @Sendable (String?, String?) -> Void)
    func scriptBlessings(reply: @escaping @Sendable (Data?, String?) -> Void)
    func removeScriptEndorsement(_ path: String, revision: String, launcher: String, reply: @escaping @Sendable (String?) -> Void)
    func endorseScript(_ path: String, revision: String, launcher: String, runtime: String, reply: @escaping @Sendable (String?) -> Void)
    func revokeScript(_ path: String, revision: String, reply: @escaping @Sendable (String?) -> Void)
    func gpgState(_ slot: Int, reply: @escaping @Sendable (Data?, String?) -> Void)
    func changeGPG(_ data: Data, reply: @escaping @Sendable (String?) -> Void)
    func sshState(reply: @escaping @Sendable (Data?, String?) -> Void)
    func changeSSH(_ data: Data, reply: @escaping @Sendable (String?) -> Void)
    func toolUpdateState(_ tool: String, reply: @escaping @Sendable (Data?, String?) -> Void)
    func publishTool(_ tool: String, candidate: String, replacing: String, reply: @escaping @Sendable (String?, String?) -> Void)
    func toolApprovalState(_ tool: String, reply: @escaping @Sendable (Data?, String?) -> Void)
    func editToolGate(_ data: Data, tool: String, reply: @escaping @Sendable (String?) -> Void)
    func decideToolApproval(_ id: String, tool: String, action: String, configuration: Data?, reply: @escaping @Sendable (String?) -> Void)
    func controlToolTemporary(_ id: String, tool: String, action: String, reply: @escaping @Sendable (String?) -> Void)
    func addKeyringEntry(_ service: String, account: String, value: String, reply: @escaping @Sendable (String?) -> Void)
    func keyringSummaries(reply: @escaping @Sendable (Data?, String?) -> Void)
    func launcherSettings(reply: @escaping @Sendable (Data?, String?) -> Void)
    func setLauncherSettings(_ data: Data, reply: @escaping @Sendable (String?) -> Void)
    func keychainDefaults(reply: @escaping @Sendable (Data?, String?, String?) -> Void)
    /// A nil approval revision leaves the machine’s Touch ID policy unchanged.
    func setKeychainDefaults(_ data: Data, requireTouchID: Bool, approvalRevision: String?, reply: @escaping @Sendable (String?) -> Void)
    func migrateToolCredentials(_ batch: Data, reply: @escaping @Sendable (Data?, String?) -> Void)
    func awsProfiles(reply: @escaping @Sendable (Data?, String?) -> Void)
    func importAWSProfile(_ profile: String, digest: String, reply: @escaping @Sendable (String?) -> Void)
    func deleteAWSCredential(_ profile: String, reply: @escaping @Sendable (String?) -> Void)
    func saveAWSCredential(_ value: Data, profile: String, reply: @escaping @Sendable (String?) -> Void)
    func updateState(reply: @escaping @Sendable (Data?, String?) -> Void)
    func configureUpdates(_ data: Data, expected: String, reply: @escaping @Sendable (String?) -> Void)
    func updateGH(candidate: String, replacing: String, reply: @escaping @Sendable (String?, String?) -> Void)
    func editGate(_ data: Data, reply: @escaping @Sendable (String?) -> Void)
    func approvalRequiresTouchID(reply: @escaping @Sendable (Bool) -> Void)
    func setApprovalTouchID(_ enabled: Bool, revision: String, reply: @escaping @Sendable (String?) -> Void)
    func controlTemporary(_ id: String, action: String, reply: @escaping @Sendable (String?) -> Void)
    func approvalState(reply: @escaping @Sendable (Data?, String?) -> Void)
    func decideApproval(_ id: String, action: String, configuration: Data?, reply: @escaping @Sendable (String?) -> Void)
    func refreshBundledCLI(reply: @escaping @Sendable (String?, String?) -> Void)
    func ghStatus(reply: @escaping @Sendable (String?, String?) -> Void)
    func installGH(reply: @escaping @Sendable (String?, String?) -> Void)
    func removeGH(reply: @escaping @Sendable (String?, String?) -> Void)
    func snapshot(version: Int, reply: @escaping @Sendable (Data?, String?) -> Void)
    func setLoginEnabled(_ enabled: Bool, version: Int, reply: @escaping @Sendable (Data?, String?) -> Void)
}

@objc public protocol AppEvents {
    @objc optional func packageInstallationProgress(_ message: String)
    func showTool(_ tool: String, requestID: String?)
    func helperWillQuit(reply: @escaping @Sendable () -> Void)
}

public struct EngineSnapshot: Codable, Sendable, Equatable {
    public static let protocolVersion = 1
    public let version: Int
    public let processID: Int32
    public let startedAt: Date
    public let loginEnabled: Bool
    public let credentialOperationsAvailable: Bool

    public init(processID: Int32, startedAt: Date, loginEnabled: Bool, credentialOperationsAvailable: Bool = false) {
        version = Self.protocolVersion
        self.processID = processID
        self.startedAt = startedAt
        self.loginEnabled = loginEnabled
        self.credentialOperationsAvailable = credentialOperationsAvailable
    }

    public static func decode(_ data: Data) throws -> Self {
        guard data.count <= 4096 else { throw IPCError.invalidSnapshot }
        let snapshot = try JSONDecoder().decode(Self.self, from: data)
        guard snapshot.version == protocolVersion, snapshot.processID > 0 else { throw IPCError.invalidSnapshot }
        return snapshot
    }
}

public enum IPCError: Error { case invalidSnapshot, unsupportedVersion }

public actor Engine {
    private let startedAt = Date()
    private let processID = ProcessInfo.processInfo.processIdentifier
    private let loginEnabled: @Sendable () -> Bool
    private let credentialOperationsAvailable: Bool
    private let updateLogin: @Sendable (Bool) throws -> Void

    public init(loginEnabled: @escaping @Sendable () -> Bool, credentialOperationsAvailable: Bool = false, updateLogin: @escaping @Sendable (Bool) throws -> Void) {
        self.loginEnabled = loginEnabled
        self.credentialOperationsAvailable = credentialOperationsAvailable
        self.updateLogin = updateLogin
    }

    public func snapshot(version: Int) throws -> Data {
        guard version == EngineSnapshot.protocolVersion else { throw IPCError.unsupportedVersion }
        return try JSONEncoder().encode(EngineSnapshot(processID: processID, startedAt: startedAt, loginEnabled: loginEnabled(), credentialOperationsAvailable: credentialOperationsAvailable))
    }

    public func setLoginEnabled(_ enabled: Bool, version: Int) throws -> Data {
        guard version == EngineSnapshot.protocolVersion else { throw IPCError.unsupportedVersion }
        try updateLogin(enabled)
        return try snapshot(version: version)
    }
}
