import Foundation

public struct GitSSHOperation: Equatable, Sendable {
    // Ignore user/system SSH configuration, use a fresh session, and authenticate
    // exclusively through the managed agent. Git may append only the arguments below.
    static let transport = ["-F", "/dev/null", "-S", "none", "-T", "-a", "-x",
                            "-oBatchMode=yes", "-oIdentityFile=none", "-oPreferredAuthentications=publickey",
                            "-oStrictHostKeyChecking=yes", "-oIdentityAgent=%d/.local/share/irnbru/ssh-agent.sock"]
    public static let sshCommand = (["/usr/bin/ssh"] + transport).joined(separator: " ")
    static let repeatedBatchMode = ["-o", "BatchMode=yes"]
    public let service: String
    public let destination: String
    public let repository: String
    public var classification: SecretGateRequestClassification { isPush ? .mutating : .readOnly }
    public var title: String { classification == .mutating ? "Git push" : "Git read" }

    package var isPush: Bool { service == "git-receive-pack" }
    package var windowTitle: String { isPush ? "Git push + read" : title }

    package struct TransportMismatch: Error {}

    static func parse(_ arguments: [String]) throws -> Self {
        let invalid = AuthorizationFailure("Use the Git transport configured by SSH Agent.")
        guard arguments.starts(with: transport) else { throw TransportMismatch() }
        var args = arguments.dropFirst(transport.count)
        if args.starts(with: repeatedBatchMode) { args = args.dropFirst(repeatedBatchMode.count) }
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

    /// Other tools retain the ordinary SSH gate. Git requests must pass
    /// the restricted invocation checks to receive Git-specific permissions.
    public static func capture(_ evidence: ExecutionEvidence) throws -> Self? {
        let parents = evidence.ancestors.dropFirst(evidence.claudeGitShell == nil ? 0 : 1)
        guard evidence.kind == .sshClient, let parent = parents.first, try parent.isGitSSHParent()
        else {
            if evidence.arguments.starts(with: transport) {
                throw AuthorizationFailure("The managed Git transport requires Apple or IrnBru Git.")
            }
            return nil
        }
        try parent.validate()
        let ssh = evidence.target
        let appleSSH = try ssh.path == "/usr/bin/ssh" && ssh.matchesAppleTool("com.apple.ssh")
        guard appleSSH || ProtectedLauncher.isInstalledTool(ssh.path, formula: "openssh", executable: "ssh")
        else { throw AuthorizationFailure("The managed Git transport requires Apple or IrnBru SSH.") }
        try evidence.target.validate()
        return try parse(evidence.arguments)
    }
}

extension ProcessExecution {
    func isGitSSHParent() throws -> Bool {
        guard URL(fileURLWithPath: path).lastPathComponent == "git" else { return false }
        return try matchesAppleTool("com.apple.git") || ProtectedLauncher.isInstalledTool(path, formula: "git", executable: "git")
    }
}

// Claude Desktop wraps core.sshCommand to change directory and disable prompts.
// Git supplies the command again as $0 and forwards the service arguments via "$@".
enum ClaudeGitSSH {
    static func matches(shell: [String], ssh: [String]) -> Bool {
        let prefix = GitSSHOperation.transport + GitSSHOperation.repeatedBatchMode
        guard ssh.starts(with: prefix), (try? GitSSHOperation.parse(ssh)) != nil else { return false }
        let command = "cd / && " + GitSSHOperation.sshCommand + " " + GitSSHOperation.repeatedBatchMode.joined(separator: " ")
        let expected = ["/bin/sh", "-c", command + " \"$@\"", command] + ssh.dropFirst(prefix.count)
        return shell.elementsEqual(expected) { $0.utf8.elementsEqual($1.utf8) }
    }

    static func launchers(ancestors: [ProcessExecution], ssh: ProcessExecution, arguments: [String],
                          settings: LauncherSettings, seals: RequestSeals?) throws -> [VerifiedLauncher]? {
        guard ancestors.count >= 3, ancestors[0].path == "/bin/bash", ssh.path == "/usr/bin/ssh" else { return nil }
        let shell = ancestors[0], git = ancestors[1], app = ancestors[2]
        let identifier = "com.anthropic.claudefordesktop"
        guard try matches(shell: processCommandLine(shell.pid), ssh: arguments),
              try shell.matchesAppleTool("com.apple.bash"), try git.isGitSSHParent(),
              try ssh.matchesAppleTool("com.apple.ssh"),
              let signed = processSigningInformation(pid: app.pid, requirement: try requirement(
                "anchor apple generic and identifier \"" + identifier + "\" and certificate leaf[subject.OU] = Q6L2SF6YDW"
              ), mode: .launcher), signed.matchesRequirement else { return nil }
        let candidates = try verifiedLaunchers(app, settings: settings, seals: seals)
        guard candidates.contains(where: { $0.identifier == identifier && $0.bundlePath != nil && $0.endorsedHelperRequirement == nil }) else { return nil }
        try app.validate()
        return candidates
    }
}
