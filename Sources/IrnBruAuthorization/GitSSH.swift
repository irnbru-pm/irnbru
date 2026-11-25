import Foundation

public enum GitSSHAccess: String, Codable, CaseIterable, Sendable {
    case deny, read, push

    public var title: String {
        switch self {
        case .deny: "Deny"
        case .read: "Allow reads"
        case .push: "Allow reads and pushes"
        }
    }

    public func allows(_ operation: GitSSHOperation) -> Bool {
        self == .push || (self == .read && operation.classification == .readOnly)
    }
}

public struct GitSSHOperation: Equatable, Sendable {
    // Ignore user/system SSH configuration, use a fresh session, and authenticate
    // exclusively through the managed agent. Git may append only the arguments below.
    static let transport = ["-F", "/dev/null", "-S", "none", "-T", "-a", "-x",
                            "-oBatchMode=yes", "-oIdentityFile=none", "-oPreferredAuthentications=publickey",
                            "-oStrictHostKeyChecking=yes", "-oIdentityAgent=%d/.local/share/irnbru/ssh-agent.sock"]
    public static let sshCommand = (["/usr/bin/ssh"] + transport).joined(separator: " ")
    public let service: String
    public let destination: String
    public let repository: String
    public var classification: SecretGateRequestClassification { service == "git-receive-pack" ? .mutating : .readOnly }
    public var title: String { classification == .mutating ? "Git push" : "Git read" }

    static func parse(_ arguments: [String]) throws -> Self {
        let invalid = AuthorizationFailure("Choose the supported transport in git + ssh settings.")
        guard arguments.starts(with: transport) else { throw invalid }
        var args = arguments.dropFirst(transport.count)
        if args.starts(with: ["-o", "SendEnv=GIT_PROTOCOL"]) { args = args.dropFirst(2) }
        var port = ""
        if args.first == "-p" {
            args = args.dropFirst()
            guard let value = args.popFirst(), let number = UInt16(value), number > 0, String(number) == value else { throw invalid }
            port = ":" + value
        }
        guard args.count == 2, let host = args.popFirst(), let command = args.first,
              host.wholeMatch(of: /(?:[A-Za-z0-9_][A-Za-z0-9_.-]*@)?(?:[A-Za-z0-9][A-Za-z0-9.-]*|\[[A-Fa-f0-9:]+\])/) != nil,
              let match = command.wholeMatch(of: /(git-upload-pack|git-upload-archive|git-receive-pack) '([A-Za-z0-9_.\/~][A-Za-z0-9_.\/~ +@-]*)'/) else { throw invalid }
        return Self(service: String(match.1), destination: host + port, repository: String(match.2))
    }

    /// Other tools retain the ordinary SSH gate. Apple Git requests must pass
    /// the restricted invocation checks before any enrolled key can be used.
    public static func capture(_ evidence: ExecutionEvidence, enabled: Bool) throws -> Self? {
        if !enabled {
            guard !evidence.arguments.starts(with: transport) else {
                throw AuthorizationFailure("Git + SSH is turned off for all repositories.")
            }
            return nil
        }
        guard evidence.kind == .sshClient, let parent = evidence.ancestors.first,
              try liveProcessSigningInformation(pid: parent.pid, requirement: requirement("anchor apple and identifier com.apple.git"))?.matchesRequirement == true
        else {
            if evidence.arguments.starts(with: transport) {
                throw AuthorizationFailure("The managed Git transport requires a verified Apple Git parent.")
            }
            return nil
        }
        try parent.validate()
        guard evidence.target.path == "/usr/bin/ssh",
              try liveProcessSigningInformation(pid: evidence.target.pid, requirement: requirement("anchor apple and identifier com.apple.ssh"))?.matchesRequirement == true
        else { throw AuthorizationFailure("Apple Git requires the system SSH client.") }
        try evidence.target.validate()
        return try parse(evidence.arguments)
    }
}
