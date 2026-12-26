import Foundation
import Security
import Testing
@testable import IrnBruAuthorization

@Test func applePlatformLauncherStillChecksEntitlements() {
    let platform: [CFString: Any] = [kSecCodeInfoStatus: NSNumber(value: SecCodeStatus.platform.rawValue)]
    #expect(launcherRuntimeProtection(signingInformation: platform) == .hardened)
    var unsafe = platform
    unsafe[kSecCodeInfoEntitlementsDict] = ["com.apple.security.get-task-allow": true]
    #expect(!launcherRuntimeProtection(signingInformation: unsafe).allowsSecretGateAccess)
}

@Test(arguments: ["/bin/bash", "/opt/bru/bin/bash"].filter { FileManager.default.isExecutableFile(atPath: $0) })
func shellScriptsCannotPassThroughLauncherPermissions(path: String) throws {
    let shell = Process()
    shell.executableURL = URL(fileURLWithPath: path)
    // The child reports its own PID after exec. Reading $! in the parent
    // can race the child getting its process identity.
    shell.arguments = ["-c", "/bin/sh -c 'echo $$; read line'; exit $?"]
    let input = Pipe(), output = Pipe()
    shell.standardInput = input
    shell.standardOutput = output
    try shell.run()
    defer {
        try? input.fileHandleForWriting.close()
        shell.waitUntilExit()
    }
    let line = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
    let child = try #require(Int32(line.trimmingCharacters(in: .whitespacesAndNewlines)))
    let target = try ProcessExecution.capture(child)

    let settings = try JSONDecoder().decode(LauncherSettings.self,
        from: Data(#"{"launchers":{},"allowShellIntermediaries":true}"#.utf8))
    var reason: String?
    let (chain, launchers, _) = try ExecutionEvidence.ancestry(of: target, settings: settings, onBlock: { reason = $0.reason })
    #expect(chain.first?.pid == shell.processIdentifier)
    #expect(launchers.isEmpty)
    #expect(reason == "A shell cannot pass through launcher permissions.")
}

@Test(arguments: ["/usr/bin/python3", "/opt/bru/bin/python3"].filter { FileManager.default.isExecutableFile(atPath: $0) })
func pythonCannotPassThroughLauncherPermissions(path: String) throws {
    let python = Process(), input = Pipe(), output = Pipe()
    python.executableURL = URL(fileURLWithPath: path)
    python.arguments = ["-I", "-S", "-c", """
        import subprocess
        p = subprocess.Popen(['/bin/cat'])
        print(p.pid, flush=True)
        p.wait()
        """]
    python.standardInput = input
    python.standardOutput = output
    try python.run()
    defer {
        try? input.fileHandleForWriting.close()
        python.waitUntilExit()
    }
    let line = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
    let child = try ProcessExecution.capture(#require(Int32(line.trimmingCharacters(in: .whitespacesAndNewlines))))
    var reason: String?
    let (_, launchers, _) = try ExecutionEvidence.ancestry(of: child, settings: LauncherSettings(),
        onBlock: { reason = $0.reason })
    #expect(launchers.isEmpty)
    #expect(reason == "Python cannot pass through launcher permissions.")
}

// Run from a ChatGPT Codex shell to verify the actual signed app and its nested helpers.
@Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_TEST_CHATGPT_ANCESTRY"] == "1"))
func chatGPTIsIdentifiedAboveUnendorsedIntermediaries() throws {
    let target = try ProcessExecution.capture(getpid())
    let (_, launchers, application) = try ExecutionEvidence.ancestry(of: target, kind: .gpg, settings: LauncherSettings())
    let launcher = try #require(application)
    #expect(launchers.isEmpty)
    #expect(launcher.name == "ChatGPT")
    #expect(launcher.bundlePath?.hasSuffix("/ChatGPT.app") == true)
    #expect(launcher.runtime.secretGateAdmissionRequirement != nil)
}

// Supply a live interactive Terminal shell to exercise both original-parent edges.
@Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_TEST_TERMINAL_SHELL_PID"] != nil))
func terminalLoginRelayResolvesVerifiedLauncher() throws {
    let pid = try #require(Int32(ProcessInfo.processInfo.environment["IRNBRU_TEST_TERMINAL_SHELL_PID"] ?? ""))
    let shell = try ProcessExecution.capture(pid)
    let (ancestors, launchers, _) = try ExecutionEvidence.ancestry(of: shell, settings: LauncherSettings())
    let evidence = ExecutionEvidence(kind: .fly, target: shell, targetCodeHash: Data(), ancestors: ancestors,
                                     launchers: launchers, arguments: ["auth", "whoami"], workingDirectory: "/")
    let terminal = try #require(evidence.launchers.first { $0.identifier == "com.apple.Terminal" })
    #expect(terminal.runtime == .hardened)
    let context = FlyContext(app: nil, command: "flyctl auth whoami")
    let request = try CredentialRequest(operation: .use, key: context.key, credentialRevision: nil,
                                        evidence: evidence, tool: .fly, flyContext: context)
    #expect(GateConfiguration().decision(for: request) == .allow)
}

// Supply a live managed gh process launched by a shell in an isolated herdr session.
// Exercise the saved policy format without changing the user's Keychain.
@Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_TEST_HERDR_GH_PID"] != nil))
func herdrShellDoesNotInheritEnrolledReadRule() async throws {
    let pid = try #require(Int32(ProcessInfo.processInfo.environment["IRNBRU_TEST_HERDR_GH_PID"] ?? ""))
    let target = try ProcessExecution.capture(pid)
    #expect(target.path == URL(fileURLWithPath: "/opt/bru/bin/gh").resolvingSymlinksInPath().path)
    let bin = URL(fileURLWithPath: "/opt/bru/bin/herdr")
    let scan = try await LauncherScan.inspect(bin)
    #expect(scan.preferences.name.lowercased() == "herdr")
    #expect(scan.preferences.path == bin.resolvingSymlinksInPath().path)
    var settings = LauncherSettings()
    settings.launchers[scan.requirement] = scan.preferences
    let (ancestors, launchers, _) = try ExecutionEvidence.ancestry(of: target, settings: settings)
    #expect(!launchers.contains { $0.requirement == scan.requirement })
    let arguments = try processArguments(pid)
    try #require(arguments.starts(with: ["pr", "list"]))
    var evidence = ExecutionEvidence(kind: .github, target: target, targetCodeHash: Data(), ancestors: ancestors,
                                     launchers: launchers, arguments: arguments, workingDirectory: "/")
    evidence.settings = settings
    let request = try CredentialRequest(operation: .use, key: "GH_TOKEN_TEST", credentialRevision: UUID(), evidence: evidence)
    var policy = GateConfiguration(defaultAccess: .noAccess)
    #expect(policy.decision(for: request) == .approvalRequired)
    policy.launchers[scan.requirement] = LauncherRule(access: .readOnly, runtime: .protectedInstallation)
    let saved = try JSONDecoder().decode(GateConfiguration.self, from: JSONEncoder().encode(policy))
    try saved.validate()
    #expect(saved.decision(for: request) == .approvalRequired)
}

@Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/opt/bru/opt/node/bin/npm")))
func localNpmLifecycleDoesNotInheritThroughAnUnendorsedShell() async throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: home) }
    // A harmless local child stands in for a credential client. Keep its
    // lifecycle shell alive so we can inspect the original parent edges.
    let package = #"{"name":"fixture","version":"1.0.0","scripts":{"postinstall":"/bin/sleep 5 & echo $! > child; wait"}}"#
    try Data(package.utf8).write(to: home.appendingPathComponent("package.json"))
    let npm = Process()
    npm.currentDirectoryURL = home
    npm.executableURL = URL(fileURLWithPath: "/opt/bru/opt/node/bin/npm")
    npm.environment = ["HOME": home.path, "PATH": "/opt/bru/opt/node/bin:/usr/bin:/bin"]
    npm.arguments = ["install", "--offline", "--no-audit", "--no-fund", "--silent"]
    try npm.run()
    defer { if npm.isRunning { npm.terminate() }; npm.waitUntilExit() }
    let file = home.appendingPathComponent("child")
    let deadline = ContinuousClock.now + .seconds(5)
    var pid: Int32?
    while pid == nil && npm.isRunning && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(25))
        pid = (try? String(contentsOf: file, encoding: .utf8)).flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }
    let child = try ProcessExecution.capture(#require(pid))
    var blocked: String?
    let (parents, launchers, _) = try ExecutionEvidence.ancestry(of: child, kind: .github,
        settings: LauncherSettings(), onBlock: { blocked = $0.reason })
    #expect(parents.contains { $0.pid == npm.processIdentifier })
    #expect(launchers.isEmpty)
    #expect(blocked == "A shell cannot pass through launcher permissions.")
}

@Test func intermediaryPermissionRequiresExactLauncherAndPath() throws {
    let execution = try ProcessExecution.capture(getpid())
    func route(_ id: String, _ path: String) -> LauncherIntermediary {
        .init(path: path, identity: .protectedPath(path), launcher: .init(execution: execution, identifier: id, requirement: id, runtime: .hardened, name: "Agent"))
    }
    let initial = LauncherSettings()
    let shell = route("agent", "/opt/bru/bin/zsh")
    let saved = try JSONDecoder().decode(LauncherSettings.self, from: JSONEncoder().encode(shell.adding(to: initial)))
    #expect(saved.revision != initial.revision)
    #expect(shell.isAllowed(in: saved))
    #expect(!route("other", "/opt/bru/bin/zsh").isAllowed(in: saved))
    #expect(!route("agent", "/opt/bru/bin/bash").isAllowed(in: saved))
    #expect(!route("agent", "/tmp/zsh").isAllowed(in: saved))
    #expect(throws: AuthorizationFailure.self) { try saved.validateIntermediaryEdit(from: initial) }
    try initial.validateIntermediaryEdit(from: saved)
    #expect(saved.launchers["agent"]?.toolReferences == [])
}

@Test func intermediaryCannotTransferToAnotherIdentityOrDetachedProvenance() throws {
    let execution = try ProcessExecution.capture(getppid())
    let target = try ProcessExecution.capture(getpid())
    let owner = VerifiedLauncher(execution: execution, identifier: "app", requirement: "app", runtime: .hardened, name: "Agent")
    let helper = VerifiedLauncher(execution: execution, identifier: "child", requirement: "child", runtime: .hardened, name: "Agent")
    let route = LauncherIntermediary(path: "/bin/zsh", identity: .signed(requirement: "zsh", identifier: "com.apple.zsh", runtime: .hardened), launcher: owner)
    var evidence = ExecutionEvidence(kind: .github, target: target, targetCodeHash: Data(),
        ancestors: [execution], launchers: [owner, helper], arguments: [], workingDirectory: "/")
    evidence.intermediary = route
    let original = evidence.settings
    evidence.settings = route.adding(to: original)
    #expect(evidence.admitsLauncher(owner))
    #expect(evidence.admitsApprovalWindow(owner, legacyRule: nil))
    #expect(!evidence.admitsLauncher(helper))
    #expect(!evidence.admitsApprovalWindow(helper, legacyRule: nil))
    var retained = RetainedProvenance()
    retained.remember(evidence, launchers: evidence.launchers)
    var detached = ExecutionEvidence(kind: .github, target: target, targetCodeHash: Data(),
        ancestors: [], launchers: [], arguments: [], workingDirectory: "/")
    detached.settings = evidence.settings
    #expect(retained.resolve(detached).isEmpty)
    evidence.settings = original
    #expect(!evidence.admitsLauncher(owner))
    #expect(!evidence.admitsApprovalWindow(owner, legacyRule: nil))
}

@Test func signedIntermediaryFollowsIdentityAcrossLocations() throws {
    let execution = try ProcessExecution.capture(getpid())
    let owner = VerifiedLauncher(execution: execution, identifier: "app", requirement: "app", runtime: .hardened, name: "Agent")
    func route(_ path: String, _ requirement: String, runtime: LauncherRuntimeRequirement = .hardened) -> LauncherIntermediary {
        .init(path: path, identity: .signed(requirement: requirement, identifier: "python", runtime: runtime), launcher: owner)
    }
    let original = "/Applications/Example/Python"
    let saved = try JSONEncoder().encode(route(original, "vendor A").adding(to: LauncherSettings()))
    #expect(!String(decoding: saved, as: UTF8.self).contains("Example"))
    let settings = try JSONDecoder().decode(LauncherSettings.self, from: saved)
    #expect(route("/Applications/Updated/Python", "vendor A").isAllowed(in: settings))
    #expect(!route(original, "vendor B").isAllowed(in: settings))
    #expect(!route(original, "vendor A", runtime: .hardenedAllowingLibraryValidationDisabled).isAllowed(in: settings))
    #expect(!LauncherIntermediary(path: original, identity: .protectedPath(original), launcher: owner).isAllowed(in: settings))
}

@Test func liveIntermediaryRejectsAdHocCopiesOutsideProtectedTree() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let copy = dir.appendingPathComponent("zsh")
    try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/zsh"), to: copy)
    func identity(_ path: String) throws -> (identity: IntermediaryIdentity, appleSigned: Bool)? {
        let shell = Process(), input = Pipe(), ready = Pipe()
        shell.executableURL = URL(fileURLWithPath: path)
        shell.arguments = ["-f", "-c", "printf x; read line"]
        shell.standardInput = input
        shell.standardOutput = ready
        try shell.run()
        defer { try? input.fileHandleForWriting.close(); shell.waitUntilExit() }
        // Wait for the shell to finish startup before pinning its execution identity.
        try #require(try ready.fileHandleForReading.read(upToCount: 1) == Data("x".utf8))
        return try ProcessExecution.capture(shell.processIdentifier).intermediaryIdentity()
    }
    let system = try #require(try identity("/bin/zsh"))
    #expect(system.appleSigned)
    for path in ["/bin/sh", "/bin/bash"] {
        #expect(try identity(path)?.appleSigned == true)
    }
    guard case .signed(_, "com.apple.zsh", _) = system.identity else { Issue.record("Missing signed shell identity"); return }
    #expect(try identity(copy.path)?.identity == system.identity)
    let sign = Process()
    sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
    sign.arguments = ["--force", "--sign", "-", copy.path]
    try sign.run()
    sign.waitUntilExit()
    try #require(sign.terminationStatus == 0)
    #expect(try identity(copy.path) == nil)
}

@Test(arguments: [ManagedTarget.github, .blessedScriptRun])
func nestedIntermediaryBlocksEvenIndependentlyEnrolledPython(kind: ManagedTarget) throws {
    let shell = Process(), input = Pipe(), output = Pipe()
    shell.executableURL = URL(fileURLWithPath: "/bin/zsh")
    shell.arguments = ["-f", "-c", """
        /usr/bin/python3 -I -S -c 'import subprocess
        p = subprocess.Popen(["/bin/cat"])
        print(p.pid, flush=True)
        p.wait()'
        exit $?
        """]
    shell.standardInput = input
    shell.standardOutput = output
    try shell.run()
    defer { try? input.fileHandleForWriting.close(); shell.waitUntilExit() }
    let line = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
    let child = try ProcessExecution.capture(#require(Int32(line.trimmingCharacters(in: .whitespacesAndNewlines))))
    var settings = LauncherSettings()
    settings.launchers[ToolLauncher.python.key] = LauncherPreferences(name: "Python", path: "")
    var block: ExecutionEvidence.InheritanceBlock?
    let (chain, launchers, display) = try ExecutionEvidence.ancestry(of: child, kind: kind, settings: settings,
        onIntermediary: { _ in Issue.record("Offered permanent permission for a nested interpreter") },
        onBlock: { block = $0 })
    #expect(launchers.isEmpty)
    let python = try #require(display)
    #expect(python.requirement == ToolLauncher.python.key)
    #expect(block == .multipleIntermediaries(outer: "zsh", inner: URL(fileURLWithPath: python.execution.path).lastPathComponent))
    var evidence = ExecutionEvidence(kind: kind, target: child, targetCodeHash: Data(), ancestors: chain,
        launchers: launchers, arguments: ["pr", "list"], workingDirectory: "/")
    evidence.inheritanceBlock = block
    evidence.launcherBehindIntermediary = python
    evidence.settings = settings
    #expect(!evidence.admitsApprovalWindow(python, legacyRule: nil))
    #expect(!evidence.admitsLauncher(python))
    #expect(evidence.intermediaryOffer == nil)
    if kind == .blessedScriptRun {
        #expect(try scriptFixture(endorsing: python.requirement).requiresRunApproval(evidence))
        return
    }
    let request = try CredentialRequest(operation: .use, key: "GH_TOKEN_TEST", credentialRevision: UUID(), evidence: evidence)
    var policy = GateConfiguration(defaultAccess: .fullIncludingSecretDumps)
    #expect(policy.decision(for: request) == .approvalRequired)
    policy.launchers[python.requirement] = LauncherRule(access: .noAccess, denial: .readOnly, runtime: .hardened)
    #expect(policy.decision(for: request, launchers: [python]) == .deny)
}

private func scriptFixture(endorsing requirement: String? = nil) throws -> ScriptBlessing {
    let contents = Data("#!/bin/bash\n# --- irnbru\n# policies:\n#   gh: write\n# ---\ntrue\n".utf8)
    return try ScriptBlessing(path: "/tmp/script.sh", contents: contents,
                              endorsedLaunchers: requirement.map { [$0: .hardened] } ?? [:])
}

@Test(arguments: ["first", "second"])
func blessedRunNeedsBothTrustAndEndorsement(argument: String) throws {
    let parent = try ProcessExecution.capture(getppid())
    let target = try ProcessExecution.capture(getpid())
    let owner = VerifiedLauncher(execution: parent, identifier: "app", requirement: "app", runtime: .hardened, name: "Agent")
    let helper = VerifiedLauncher(execution: parent, identifier: "child", requirement: "child", runtime: .hardened, name: "Agent")
    let route = LauncherIntermediary(path: "/bin/zsh", identity: .signed(requirement: "zsh", identifier: "com.apple.zsh", runtime: .hardened),
                                     launcher: owner, additionalIdentities: [helper])
    func run(_ launchers: [VerifiedLauncher]) -> ExecutionEvidence {
        ExecutionEvidence(kind: .blessedScriptRun, target: target, targetCodeHash: Data(), ancestors: [parent],
                          launchers: launchers, arguments: ["run", "/tmp/script.sh", argument], workingDirectory: "/")
    }
    let endorsed = try scriptFixture(endorsing: owner.requirement)
    let unendorsed = try scriptFixture()
    #expect(!endorsed.requiresRunApproval(run([owner])))
    #expect(unendorsed.requiresRunApproval(run([owner])))
    var blocked = run([])
    blocked.intermediary = route
    blocked.launcherBehindIntermediary = owner
    blocked.inheritanceBlock = .unapproved("Untrusted shell")
    #expect(blocked.intermediaryOffer == route)
    #expect(endorsed.requiresRunApproval(blocked))
    var trusted = try #require(blocked.expectedAfterTrust(route.adding(to: blocked.settings)))
    #expect(trusted.intermediaryOffer == nil)
    #expect(!endorsed.requiresRunApproval(trusted))
    #expect(unendorsed.requiresRunApproval(trusted))
    #expect(try scriptFixture(endorsing: helper.requirement).requiresRunApproval(trusted))
    trusted.settings = blocked.settings
    #expect(endorsed.requiresRunApproval(trusted))
}

@Test func terminalEnrollmentOnlyAcceptsLiveAppleZshIdentityAsDefault() async throws {
    let shell = Process(), input = Pipe(), ready = Pipe()
    shell.executableURL = URL(fileURLWithPath: "/bin/zsh")
    shell.arguments = ["-f", "-c", "printf x; read line"]
    shell.standardInput = input
    shell.standardOutput = ready
    try shell.run()
    defer { try? input.fileHandleForWriting.close(); shell.waitUntilExit() }
    try #require(try ready.fileHandleForReading.read(upToCount: 1) == Data("x".utf8))
    let zsh = try #require(try ProcessExecution.capture(shell.processIdentifier).intermediaryIdentity())
    #expect(zsh.appleSigned)
    let terminal = try await LauncherScan.inspect(URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"))
    let id = terminal.requirement
    var enrolled = LauncherSettings()
    var prefs = terminal.preferences.forStorage()
    prefs.allowedIntermediaries = LauncherSettings.defaultIntermediaries(for: id)
    #expect(prefs.allowedIntermediaries == [zsh.identity])
    enrolled.launchers[id] = prefs
    try enrolled.validateIntermediaryEdit(from: LauncherSettings())

    var revoked = enrolled
    revoked.launchers[id]?.allowedIntermediaries = nil
    try revoked.validateIntermediaryEdit(from: enrolled)
    #expect(throws: AuthorizationFailure.self) { try enrolled.validateIntermediaryEdit(from: revoked) }

    var spoof = LauncherSettings()
    spoof.launchers[id + " other signer"] = prefs
    #expect(throws: AuthorizationFailure.self) { try spoof.validateIntermediaryEdit(from: LauncherSettings()) }
    for extra in [IntermediaryIdentity.protectedPath("/opt/bru/bin/zsh"),
                  .signed(requirement: "other signer", identifier: "com.apple.zsh", runtime: .hardened),
                  .signed(requirement: #"identifier "com.apple.zsh" and anchor apple"#,
                          identifier: "com.apple.zsh", runtime: .hardenedAllowingLibraryValidationDisabled)] {
        var modified = enrolled
        modified.launchers[id]?.allowedIntermediaries?.insert(extra)
        #expect(throws: AuthorizationFailure.self) { try modified.validateIntermediaryEdit(from: LauncherSettings()) }
    }
}
