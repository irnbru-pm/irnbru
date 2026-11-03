import Foundation

public enum Identity {
    public static let app = "com.automicvault.av5"
    public static let helper = "com.automicvault.av5.helper"
    public static let service = "com.automicvault.av5.engine"
    public static let team = "ZU76A67LGU"

    public static func requirement(for identifier: String) -> String {
        precondition([app, helper].contains(identifier))
        return "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\" and identifier \"\(identifier)\" and ! entitlement[\"com.apple.security.get-task-allow\"] exists"
    }
}

@objc public protocol EngineService {
    func ghStatus(reply: @escaping @Sendable (String?, String?) -> Void)
    func installGH(reply: @escaping @Sendable (String?, String?) -> Void)
    func removeGH(reply: @escaping @Sendable (String?, String?) -> Void)
    func snapshot(version: Int, reply: @escaping @Sendable (Data?, String?) -> Void)
    func setLoginEnabled(_ enabled: Bool, version: Int, reply: @escaping @Sendable (Data?, String?) -> Void)
}

@objc public protocol AppEvents {
    func helperWillQuit(reply: @escaping @Sendable () -> Void)
}

public struct EngineSnapshot: Codable, Sendable, Equatable {
    public static let protocolVersion = 1
    public let version: Int
    public let processID: Int32
    public let startedAt: Date
    public let loginEnabled: Bool
    public let credentialOperationsAvailable: Bool

    public init(processID: Int32, startedAt: Date, loginEnabled: Bool) {
        version = Self.protocolVersion
        self.processID = processID
        self.startedAt = startedAt
        self.loginEnabled = loginEnabled
        credentialOperationsAvailable = false
    }

    public static func decode(_ data: Data) throws -> Self {
        guard data.count <= 4096 else { throw IPCError.invalidSnapshot }
        let snapshot = try JSONDecoder().decode(Self.self, from: data)
        guard snapshot.version == protocolVersion, snapshot.processID > 0,
              !snapshot.credentialOperationsAvailable else { throw IPCError.invalidSnapshot }
        return snapshot
    }
}

public enum IPCError: Error { case invalidSnapshot, unsupportedVersion }

public actor Engine {
    private let startedAt = Date()
    private let processID = ProcessInfo.processInfo.processIdentifier
    private var loginEnabled: Bool
    private let updateLogin: @Sendable (Bool) throws -> Void

    public init(loginEnabled: Bool, updateLogin: @escaping @Sendable (Bool) throws -> Void) {
        self.loginEnabled = loginEnabled
        self.updateLogin = updateLogin
    }

    public func snapshot(version: Int) throws -> Data {
        guard version == EngineSnapshot.protocolVersion else { throw IPCError.unsupportedVersion }
        return try JSONEncoder().encode(EngineSnapshot(processID: processID, startedAt: startedAt, loginEnabled: loginEnabled))
    }

    public func setLoginEnabled(_ enabled: Bool, version: Int) throws -> Data {
        guard version == EngineSnapshot.protocolVersion else { throw IPCError.unsupportedVersion }
        try updateLogin(enabled)
        loginEnabled = enabled
        return try snapshot(version: version)
    }
}
