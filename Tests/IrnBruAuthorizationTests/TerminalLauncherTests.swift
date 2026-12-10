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
func shellIntermediariesRequireOptIn(path: String) throws {
    let shell = Process()
    shell.executableURL = URL(fileURLWithPath: path)
    shell.arguments = ["-c", "/bin/sleep 5 & echo $!; wait"]
    let output = Pipe()
    shell.standardOutput = output
    try shell.run()
    defer { if shell.isRunning { shell.terminate() }; shell.waitUntilExit() }
    let line = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
    let child = try #require(Int32(line.trimmingCharacters(in: .whitespacesAndNewlines)))
    let target = try ProcessExecution.capture(child)

    func blocked(settings: LauncherSettings) throws -> String? {
        var reason: String?
        _ = try ExecutionEvidence.ancestry(of: target, settings: settings, onBlock: { reason = $0 })
        return reason
    }
    var settings = LauncherSettings()
    #expect(try blocked(settings: settings) == "Shell intermediaries are disabled in Verified Launchers.")
    settings.allowShellIntermediaries = true
    #expect(try blocked(settings: settings) != "Shell intermediaries are disabled in Verified Launchers.")
    #expect(try blocked(settings: settings) != "This shell is outside the allowed Apple and IrnBru installations.")
}

@Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/Applications/Xcode.app/Contents/Developer/usr/bin/python3")))
func applePythonIntermediaryMatchesLiveSystemInterpreter() throws {
    func matches(_ path: String) throws -> Bool {
        let python = Process()
        python.executableURL = URL(fileURLWithPath: path)
        python.arguments = ["-c", "import time; print(1, flush=True); time.sleep(5)"]
        let output = Pipe()
        python.standardOutput = output
        try python.run()
        defer { if python.isRunning { python.terminate() }; python.waitUntilExit() }
        guard output.fileHandleForReading.availableData == Data("1\n".utf8) else {
            throw AuthorizationFailure("Python did not start.")
        }
        return try ProcessExecution.capture(python.processIdentifier).isApplePythonIntermediary()
    }
    #expect(try matches("/usr/bin/python3"))
    #expect(try matches("/Applications/Xcode.app/Contents/Developer/usr/bin/python3"))
    if FileManager.default.isExecutableFile(atPath: "/opt/bru/bin/python3") {
        #expect(try !matches("/opt/bru/bin/python3"))
    }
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
