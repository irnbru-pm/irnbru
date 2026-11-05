import Foundation

public struct GPGCredential: Codable, Sendable {
    public var privateKey: String
    public var publicKey: String = ""
    public var passphrase: String
    public init(privateKey: String = "", passphrase: String = "") { self.privateKey = privateKey; self.passphrase = passphrase }
}
public struct GPGConfiguration: Codable, Sendable {
    public var generation = UUID()
    public var alternateLaunchers: Set<String> = []
    public var publicKeys: [String: String] = [:]
    public init() {}
    public func key(for requirements: [String]) -> String {
        requirements.contains(where: alternateLaunchers.contains) ? "AV_GPG_AGENT_PRIVATE_KEY" : "AV_GPG_PRIVATE_KEY"
    }
}
public struct GPGSnapshot: Codable, Sendable {
    public var configuration: GPGConfiguration
    public var launchers: [String: String]
    public var error: String?
    public init(configuration: GPGConfiguration, launchers: [String: String], error: String?) {
        self.configuration = configuration; self.launchers = launchers; self.error = error
    }
}
public struct GPGEdit: Codable, Sendable {
    public var generation: UUID
    public var action: String
    public var alternate: Bool
    public var name: String
    public var email: String
    public var credential: GPGCredential?
    public var launcher: String?
    public init(generation: UUID, action: String, alternate: Bool, name: String = "", email: String = "", credential: GPGCredential? = nil, launcher: String? = nil) {
        self.generation = generation; self.action = action; self.alternate = alternate
        self.name = name; self.email = email; self.credential = credential; self.launcher = launcher
    }
}
public func isGPGSigningInvocation(_ args: [String]) -> Bool {
    args.contains { $0 == "--sign" || $0 == "--detach-sign" || ($0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("s")) }
}
