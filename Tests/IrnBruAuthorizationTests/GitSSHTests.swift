import Foundation
import Testing
@testable import IrnBruAuthorization

@Test func gitSSHAccessMatrix() throws {
    for (service, write) in [("git-upload-pack", false), ("git-upload-archive", false), ("git-receive-pack", true)] {
        let operation = try GitSSHOperation.parse(GitSSHOperation.transport + [
            "-o", "SendEnv=GIT_PROTOCOL", "-p", "2222", "git@example.org", service + " '/team/project.git'"
        ])
        let repeated = try GitSSHOperation.parse(GitSSHOperation.transport + [
            "-o", "BatchMode=yes", "-o", "SendEnv=GIT_PROTOCOL", "-p", "2222", "git@example.org", service + " '/team/project.git'"
        ])
        #expect(repeated == operation)
        #expect(operation.destination == "git@example.org:2222")
        #expect(operation.repository == "/team/project.git")
        #expect(operation.classification == (write ? .mutating : .readOnly))
    }
}

@Test func gitSSHRequiresExactlyOneConstrainedCommand() {
    let valid = ["git@example.org", "git-upload-pack 'team/project.git'"]
    for prefix in [[], ["-o", "BatchMode=yes", "-o", "SendEnv=GIT_PROTOCOL"]] {
        #expect(throws: GitSSHOperation.TransportMismatch.self) { try GitSSHOperation.parse(prefix + valid) }
    }
    for args in [
        GitSSHOperation.transport + ["-o", "BatchMode=no"] + valid,
        GitSSHOperation.transport + ["-o", "BatchMode=yes", "-o", "BatchMode=yes"] + valid,
        GitSSHOperation.transport + ["-o", "BatchMode=yes", "-A"] + valid,
        GitSSHOperation.transport + ["-A"] + valid,
        GitSSHOperation.transport + valid + ["extra"],
        GitSSHOperation.transport + ["-p", "0"] + valid,
        GitSSHOperation.transport + ["-M", valid[1]],
        GitSSHOperation.transport + ["example.org", "custom-service 'repo'"],
        GitSSHOperation.transport + ["example.org", "git-upload-pack 'repo' extra"],
    ] {
        #expect(throws: AuthorizationFailure.self) { try GitSSHOperation.parse(args) }
    }
}

@Test func verifiedGitPushNeedsReviewWithoutAnIdentifiedLauncher() throws {
    let target = try ProcessExecution.capture(getpid())
    let operation = try GitSSHOperation.parse(GitSSHOperation.transport + ["git@example.org", "git-receive-pack 'project.git'"])
    let evidence = ExecutionEvidence(kind: .sshClient, target: target, targetCodeHash: Data(), ancestors: [],
                                     launchers: [], arguments: [], workingDirectory: "/")
    let request = try CredentialRequest(operation: .use, key: "BRU_SSH_CREDENTIAL_TEST", credentialRevision: nil,
                                        evidence: evidence, tool: .ssh, gitSSH: operation, sshContext: "fixture")
    let result = GateConfiguration(defaultAccess: .fullIncludingSecretDumps).evaluation(for: request)
    #expect(result.decision == .approvalRequired)
    #expect(result.reason?.contains("could not verify a launcher") == true)
}

@Test func blessedGitPushUsesScriptPermissionAndRespectsLauncherDenial() throws {
    let process = try ProcessExecution.capture(getpid())
    let launcher = VerifiedLauncher(execution: process, identifier: "terminal", requirement: "terminal", runtime: .hardened, name: "Terminal")
    let push = try GitSSHOperation.parse(GitSSHOperation.transport + ["host", "git-receive-pack 'repo'"])
    let evidence = ExecutionEvidence(kind: .sshClient, target: process, targetCodeHash: Data(), ancestors: [],
                                     launchers: [launcher], arguments: [], workingDirectory: "/")
    let key = "BRU_SSH_CREDENTIAL_" + UUID().uuidString
    func request(_ git: GitSSHOperation?) throws -> CredentialRequest {
        try CredentialRequest(operation: .use, key: key, credentialRevision: nil, evidence: evidence, tool: .ssh, gitSSH: git, sshContext: "fixture")
    }
    var rule = LauncherRule(access: .noAccess, denial: .fullIncludingSecretDumps, runtime: .hardened)
    func policy() throws -> GateConfiguration {
        let gate = GateConfiguration(defaultAccess: .noAccess, launchers: ["terminal": rule])
        return try JSONDecoder().decode(GateConfiguration.self, from: JSONEncoder().encode(gate))
    }
    #expect(try policy().decision(for: request(push)) == .approvalRequired)
    #expect(try policy().evaluation(for: request(push), gitPermission: .allow).decision == .allow)
    rule.access = .readOnly
    let read = try GitSSHOperation.parse(GitSSHOperation.transport + ["host", "git-upload-pack 'repo'"])
    #expect(try policy().decision(for: request(read)) == .allow)
    #expect(try policy().decision(for: request(push)) == .approvalRequired)
    rule.access = .fullExceptSecretDumps
    #expect(try policy().decision(for: request(push)) == .allow)
    #expect(try policy().decision(for: request(nil)) == .deny)
    #expect(try GateConfiguration(defaultAccess: .noAccess).decision(for: request(push)) == .approvalRequired)
    rule.denial = .fullExceptSecretDumps
    #expect(try policy().evaluation(for: request(push), gitPermission: .allow).decision == .deny)
}

@Test func managedGitTransportRequiresVerifiedParent() throws {
    let process = try ProcessExecution.capture(getpid())
    func evidence(_ args: [String]) -> ExecutionEvidence {
        ExecutionEvidence(kind: .sshClient, target: process, targetCodeHash: Data(), ancestors: [],
                          launchers: [], arguments: args, workingDirectory: "/")
    }
    let managed = GitSSHOperation.transport + ["git@example.org", "git-upload-pack 'project.git'"]
    #expect(throws: AuthorizationFailure.self) { try GitSSHOperation.capture(evidence(managed)) }
    #expect(try GitSSHOperation.capture(evidence(["example.org"])) == nil)
}

@Test func gitPullInheritsThroughBothAppleGitProcesses() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    // Report the SSH PID and keep the connection pending without contacting a server.
    try "echo \"$PPID\" >&2\nexec /bin/sleep 5\n".write(to: directory.appendingPathComponent("proxy"), atomically: true, encoding: .utf8)

    func git(_ arguments: [String]) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.currentDirectoryURL = directory
        process.arguments = arguments
        process.environment = [
            "PATH": "/usr/bin:/bin", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "GIT_SSH_VARIANT": "ssh",
            "GIT_SSH_COMMAND": "/usr/bin/ssh -F /dev/null -oConnectTimeout=5 -oProxyCommand='/bin/sh ./proxy'",
        ]
        return process
    }

    let initRepo = git(["init", "--quiet"])
    try initRepo.run()
    initRepo.waitUntilExit()
    try #require(initRepo.terminationStatus == 0)

    let pull = git(["pull", "ssh://example.invalid/fixture.git", "HEAD"])
    let output = Pipe()
    pull.standardError = output
    try pull.run()
    defer { pull.waitUntilExit() }
    let line = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
    let sshPID = try #require(line.split(separator: "\n").first.flatMap { Int32($0) }, Comment(rawValue: line))
    let ssh = try ProcessExecution.capture(sshPID)
    try #require(ssh.path == "/usr/bin/ssh")
    defer { if (try? ssh.validate()) != nil { kill(sshPID, SIGTERM) } }

    var reason: String?
    let (ancestors, _, _) = try ExecutionEvidence.ancestry(of: ssh, kind: .sshClient, settings: LauncherSettings(),
                                                          onBlock: { reason = $0 })
    try #require(ancestors.count >= 3)
    #expect(try ancestors.prefix(2).allSatisfy { try $0.isGitSSHParent() })
    #expect(ancestors[1].pid == pull.processIdentifier)
    #expect(reason == "\"\(URL(fileURLWithPath: ancestors[2].path).lastPathComponent)\" isn’t approved to pass through launcher permissions.")
}

@Test(arguments: [true, false]) func agentEnablementSurvivesRetiredGitSwitch(_ enabled: Bool) throws {
    let old = Data("""
        {"version":3,"generation":"00000000-0000-0000-0000-000000000001","enabled":\(enabled),"gitSSHEnabled":\(!enabled),"credentials":[]}
        """.utf8)
    let config = try JSONDecoder().decode(SSHAgentConfiguration.self, from: old)
    #expect(config.enabled == enabled)
    let encoded = try JSONEncoder().encode(config)
    #expect(!String(decoding: encoded, as: UTF8.self).contains("gitSSHEnabled"))
}

@Test func scriptGitGrantsAuthorizeKeyUseOnlyForMatchingVerifiedServices() throws {
    func declaration(_ policies: String) throws -> ScriptDeclaration {
        try ScriptDeclaration(contents: Data("#!/bin/sh\n# --- irnbru\n# policies:\n\(policies)\n# ---\n".utf8))
    }
    let key = UUID().uuidString
    let gate = SSHAgentCredential(id: key, name: "work", publicKey: "").gateID
    let exact = "#   ssh-agent/" + key + ": trusted"
    let reader = try declaration("#   git-ssh: read-only")
    let writer = try declaration("#   git-ssh: write")
    let keyOnly = try declaration(exact)
    let both = try declaration(exact + "\n#   git-ssh: read-only")
    let read = try GitSSHOperation.parse(GitSSHOperation.transport + ["host", "git-upload-pack 'repo'"])
    let push = try GitSSHOperation.parse(GitSSHOperation.transport + ["host", "git-receive-pack 'repo'"])
    func decide(_ scopes: [ScriptDeclaration], _ git: GitSSHOperation?) -> ScriptCapabilityDecision {
        .resolve(scopes, gate: gate, classification: .mutating, gitSSH: git)
    }
    func gitPermission(_ scopes: [ScriptDeclaration]) -> ScriptCapabilityDecision {
        .resolve(scopes, gate: "git-ssh", classification: push.classification, gitSSH: push)
    }
    #expect(gitPermission([]) == .ordinaryPolicy)
    #expect(gitPermission([writer]) == .allow)
    #expect(gitPermission([writer, reader]) == .approvalRequired)
    #expect(gitPermission([keyOnly]) == .approvalRequired)
    let legacyGate = SSHAgentCredential(id: "legacy", name: "legacy", publicKey: "").gateID
    #expect(ScriptCapabilityDecision.resolve([reader], gate: legacyGate, classification: .mutating, gitSSH: read) == .allow)
    #expect(decide([reader], read) == .allow)
    #expect(decide([writer], push) == .allow)
    #expect(decide([reader, writer], push) == .approvalRequired)
    #expect(decide([reader], nil) == .approvalRequired)
    #expect(decide([reader], read).allowsAutomatically(ordinaryDecision: .approvalRequired))
    #expect(decide([writer], read).allowsAutomatically(ordinaryDecision: .approvalRequired))
    #expect(decide([writer], push).allowsAutomatically(ordinaryDecision: .approvalRequired))
    #expect(!decide([reader], read).allowsAutomatically(ordinaryDecision: .deny))
    #expect(!decide([writer], push).allowsAutomatically(ordinaryDecision: .deny))
    #expect(decide([writer], nil) == .approvalRequired)
    #expect(ScriptCapabilityDecision.resolve([writer], gate: "gh", classification: .mutating, gitSSH: push) == .approvalRequired)
    #expect(decide([both], read) == .allow)
    #expect(decide([both], push) == .approvalRequired)
    #expect(decide([keyOnly], push) == .allow)
    for level in ["local-write", "full"] {
        #expect(throws: AuthorizationFailure.self) { try declaration("#   git-ssh: " + level) }
    }
}

// Exercise the live process check used between full SSH signature verifications.
@Test func pendingSSHValidationTracksTheReviewedProcess() throws {
    let child = Process()
    let input = Pipe()
    child.executableURL = URL(fileURLWithPath: "/bin/cat")
    child.arguments = ["-u"]
    child.currentDirectoryURL = URL(fileURLWithPath: "/")
    child.standardInput = input
    try child.run()
    defer {
        input.fileHandleForWriting.closeFile()
        child.waitUntilExit()
    }
    let target = try ProcessExecution.capture(child.processIdentifier)
    let (ancestors, _, _) = try ExecutionEvidence.ancestry(of: target, settings: LauncherSettings())
    func reviewed(arguments: [String] = ["-u"], cwd: String = "/", chain: [ProcessExecution]? = nil) -> ExecutionEvidence {
        ExecutionEvidence(kind: .sshClient, target: target, targetCodeHash: Data(), ancestors: chain ?? ancestors,
                          launchers: [], arguments: arguments, workingDirectory: cwd)
    }

    let evidence = reviewed()
    try evidence.validateProcess()
    #expect(throws: AuthorizationFailure.self) { try reviewed(arguments: []).validateProcess() }
    #expect(throws: AuthorizationFailure.self) { try reviewed(cwd: "/tmp").validateProcess() }
    #expect(throws: AuthorizationFailure.self) { try reviewed(chain: ancestors + [target]).validateProcess() }

    child.terminate()
    child.waitUntilExit()
    #expect(throws: AuthorizationFailure.self) { try evidence.validateProcess() }
}

@Test(arguments: ["git-upload-pack", "git-receive-pack"])
func claudeGitSSHRequiresExactShellAndForwardedArguments(_ service: String) {
    let command = "cd / && " + GitSSHOperation.sshCommand + " -o BatchMode=yes"
    let wrapper = ["/bin/sh", "-c", command + #" "$@""#, command]
    let args = ["-o", "SendEnv=GIT_PROTOCOL", "-p", "2222", "git@example.org", service + " '/project.git'"]
    let prefix = GitSSHOperation.transport + ["-o", "BatchMode=yes"]
    let ssh = prefix + args
    #expect(ClaudeGitSSH.matches(shell: wrapper + args, ssh: ssh))
    for index in wrapper.indices {
        var changed = wrapper
        changed[index] += " "
        #expect(!ClaudeGitSSH.matches(shell: changed + args, ssh: ssh))
    }
    #expect(!ClaudeGitSSH.matches(shell: wrapper + args, ssh: GitSSHOperation.transport + args))
    #expect(!ClaudeGitSSH.matches(shell: wrapper + args, ssh: prefix + ["other", args.last!]))
    #expect(!ClaudeGitSSH.matches(shell: wrapper + args + ["extra"], ssh: ssh))
    for invalid in [["-A"] + args, ["host", "other-service 'project.git'"], args + ["extra"]] {
        #expect(!ClaudeGitSSH.matches(shell: wrapper + invalid, ssh: prefix + invalid))
    }
}
