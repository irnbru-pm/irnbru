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
    var evidence = ExecutionEvidence(kind: .sshClient, target: process, targetCodeHash: Data(), ancestors: [],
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
    evidence.inheritanceBlock = .multipleIntermediaries(outer: "bash", inner: "Python")
    #expect(try policy().decision(for: request(push)) == .approvalRequired)
    #expect(try policy().evaluation(for: request(push), gitPermission: .allow).decision == .allow)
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
    var verifiedGit: [ProcessExecution] = []
    let (ancestors, _, _) = try ExecutionEvidence.ancestry(of: ssh, kind: .sshClient, settings: LauncherSettings(),
                                                          onVerifiedGit: { verifiedGit.append($0) },
                                                          onBlock: { reason = $0.reason })
    try #require(ancestors.count >= 3)
    #expect(verifiedGit == Array(ancestors.prefix(2)))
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

@Test(arguments: [false, true])
func timedGitPushSharesOneWindowWithMatchingReads(readFirst: Bool) throws {
    let process = try ProcessExecution.capture(getpid())
    let launcher = VerifiedLauncher(execution: process, identifier: "test", requirement: "test", runtime: .hardened, name: "Test")
    let policy = UUID(), revision = UUID(), task = AgentTaskContext(provider: .codex, id: UUID())
    func scope(_ service: String, host: String = "git@example.org", repo: String = "team/project") throws -> ApprovalWindowScope {
        let arguments = GitSSHOperation.transport + [host, service + " '\(repo)'"]
        let evidence = ExecutionEvidence(kind: .sshClient, target: process, targetCodeHash: Data(), ancestors: [],
            launchers: [launcher], arguments: arguments, workingDirectory: "/")
        let request = try CredentialRequest(operation: .use, key: sshCredentialSecretName, credentialRevision: revision,
            evidence: evidence, tool: .ssh, gitSSH: GitSSHOperation.parse(arguments), sshContext: "fixture")
        var result = ApprovalWindowScope(launcher: launcher, gate: "ssh-agent/test", policyRevision: policy,
            machineRevision: nil, launcherSettingsRevision: nil, task: task, classification: request.classification,
            credential: request.key, credentialRevision: revision, awsChain: nil, destinations: [])
        try result.bindOperation(request)
        return result
    }
    let push = try scope("git-receive-pack"), read = try scope("git-upload-pack"), archive = try scope("git-upload-archive")
    let otherRepo = try scope("git-upload-pack", repo: "team/other")
    let start = ContinuousClock.now, id = UUID()
    var windows = ApprovalWindows(duration: .two)
    if readFirst {
        windows.open(read, title: "Git read", now: start)
        windows.open(archive, title: "Git read", now: start)
        #expect(!windows.allows(push, now: start))
    }
    let title = try #require(push.gitSSH).windowTitle
    var unrelated = windows
    let unrelatedID = UUID()
    unrelated.open(otherRepo, title: "Other", id: unrelatedID, now: start)
    unrelated.open(push, title: title, id: id, now: start)
    #expect(unrelated.matching(otherRepo, now: start) == unrelatedID)

    let opened = windows.open(push, title: title, id: id, now: start)
    #expect(opened)
    #expect(windows.matching(read, now: start) == id)
    #expect(windows.matching(archive, now: start) == id)
    #expect(try !windows.allows(scope("git-upload-pack", host: "git@other.org"), now: start))
    #expect(!windows.allows(otherRepo, now: start))
    func rejects(_ change: (inout ApprovalWindowScope) -> Void) -> Bool {
        var different = read
        change(&different)
        return !windows.allows(different, now: start)
    }
    #expect(rejects { $0.gitSSH = nil })
    #expect(rejects { $0.task = nil })
    #expect(rejects { $0.task = AgentTaskContext(provider: .claudeCode, id: task.id) })
    #expect(rejects { $0.task = AgentTaskContext(provider: .codex, id: UUID()) })
    #expect(rejects { $0.credential = "other" })
    #expect(rejects { $0.credentialRevision = UUID() })
    #expect(rejects { $0.gate = "ssh-agent/other" })
    #expect(rejects { $0.policyRevision = UUID() })
    #expect(rejects { $0.endpoint = nil })
    #expect(rejects { $0.scriptRevisions = [UUID()] })
    let parent = try ProcessExecution.capture(getppid())
    #expect(rejects { $0.launcher = VerifiedLauncher(execution: parent, identifier: "test", requirement: "test", runtime: .hardened, name: "Test") })

    let later = start + .seconds(80)
    let duplicate = windows.open(read, title: "Git read", now: later)
    #expect(!duplicate)
    let grants = windows.summaries(now: later)
    #expect(grants.map(\.id) == [id])
    #expect(grants.first?.name.hasPrefix("Git push + read") == true)
    #expect(grants.first?.remaining == 120)
    var revoked = windows
    revoked.end(id)
    for operation in [push, read, archive] {
        #expect(!revoked.allows(operation, now: later))
        #expect(windows.allows(operation, now: later + .seconds(119)))
        #expect(!windows.allows(operation, now: later + .seconds(120)))
    }
}

@Test func gitPushNoticeExplainsOnlyTheTimedChoice() {
    var summary = ApprovalSummary(id: UUID(), title: "Allow Git push over SSH?", credential: "key", launcher: "Test",
        classification: "Git push", details: "", remembersApproval: true, canDenyTwoMinutes: false)
    summary.gitPushWindow = true
    summary.launcherRuntime = .hardened
    #expect(summary.primaryAllowAction == "allowTimed")
    #expect(summary.windowNotice?.contains("Allow covers Git pushes and reads") == true)
    summary.hasUnendorsedIntermediary = true
    #expect(summary.primaryAllowAction == "allowOnce")
    #expect(!summary.offersWindowChoice)
    #expect(summary.windowNotice?.contains("intermediary") == true)
    summary = ApprovalSummary(id: UUID(), title: "Allow Git push over SSH?", credential: "key", launcher: "Test",
        classification: "Git push", details: "", remembersApproval: false, canDenyTwoMinutes: false)
    summary.gitPushWindow = true
    #expect(summary.windowNotice == nil)
}

@Test func sshSavedPermissionBoundaries() throws {
    let process = try ProcessExecution.capture(getpid())
    let launcher = VerifiedLauncher(execution: process, identifier: "terminal", requirement: "terminal",
                                    runtime: .hardened, name: "Terminal")
    let track = GatePolicyRegions(tool: .ssh, protection: .noAccess, denial: nil)
    #expect(track.columnCount == 3)
    for (column, service) in [(0, "git-upload-pack"), (0, "git-upload-archive"), (1, "git-receive-pack"), (2, "")] {
        let args = service.isEmpty ? ["host"] : GitSSHOperation.transport + ["host", "\(service) 'repo'"]
        let evidence = ExecutionEvidence(kind: .sshClient, target: process, targetCodeHash: Data(), ancestors: [],
                                         launchers: [launcher], arguments: args, workingDirectory: "/")
        let request = try CredentialRequest(operation: .use, key: "BRU_SSH_CREDENTIAL_TEST", credentialRevision: nil,
            evidence: evidence, tool: .ssh, gitSSH: service.isEmpty ? nil : GitSSHOperation.parse(args), sshContext: "fixture")
        for allow in 0...track.columnCount {
            for deny in allow...track.columnCount {
                let rule = LauncherRule(access: track.protection(at: allow), denial: track.denial(at: deny), runtime: .hardened)
                let policy = GateConfiguration(defaultAccess: .noAccess, launchers: [launcher.requirement: rule])
                let saved = try JSONDecoder().decode(GateConfiguration.self, from: JSONEncoder().encode(policy))
                try saved.validateSSH()
                let expected: GateDecision = column >= deny ? .deny : column < allow ? .allow : .approvalRequired
                #expect(saved.decision(for: request) == expected, "\(service) allow=\(allow) deny=\(deny)")
            }
        }
    }
}
