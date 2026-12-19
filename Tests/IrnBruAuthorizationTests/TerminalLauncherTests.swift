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
    let (chain, launchers, _) = try ExecutionEvidence.ancestry(of: target, settings: settings, onBlock: { reason = $0 })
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
        onBlock: { reason = $0 })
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
        settings: LauncherSettings(), onBlock: { blocked = $0 })
    #expect(parents.contains { $0.pid == npm.processIdentifier })
    #expect(launchers.isEmpty)
    #expect(blocked == "A shell cannot pass through launcher permissions.")
}

@Test func intermediaryPermissionRequiresExactLauncherAndPath() throws {
    let execution = try ProcessExecution.capture(getpid())
    func route(_ id: String, _ path: String) -> LauncherIntermediary {
        .init(path: path, launcher: .init(execution: execution, identifier: id, requirement: id, runtime: .hardened, name: "Agent"))
    }
    let initial = LauncherSettings()
    let shell = route("agent", "/bin/zsh")
    let saved = try JSONDecoder().decode(LauncherSettings.self, from: JSONEncoder().encode(shell.adding(to: initial)))
    #expect(saved.revision != initial.revision)
    #expect(shell.isAllowed(in: saved))
    #expect(!route("other", "/bin/zsh").isAllowed(in: saved))
    #expect(!route("agent", "/bin/bash").isAllowed(in: saved))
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
    let route = LauncherIntermediary(path: "/bin/zsh", launcher: owner)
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
