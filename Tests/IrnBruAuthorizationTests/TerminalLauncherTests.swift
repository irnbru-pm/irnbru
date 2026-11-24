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

// Supply a live interactive Terminal shell to exercise both original-parent edges.
@Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_TEST_TERMINAL_SHELL_PID"] != nil))
func terminalLoginRelayResolvesVerifiedLauncher() throws {
    let pid = try #require(Int32(ProcessInfo.processInfo.environment["IRNBRU_TEST_TERMINAL_SHELL_PID"] ?? ""))
    let shell = try ProcessExecution.capture(pid)
    let (ancestors, launchers) = try ExecutionEvidence.ancestry(of: shell, settings: LauncherSettings())
    let evidence = ExecutionEvidence(kind: .fly, target: shell, targetCodeHash: Data(), ancestors: ancestors,
                                     launchers: launchers, arguments: ["auth", "whoami"], workingDirectory: "/")
    let terminal = try #require(evidence.launchers.first { $0.identifier == "com.apple.Terminal" })
    #expect(terminal.runtime == .hardened)
    let context = FlyContext(app: nil, command: "flyctl auth whoami")
    let request = try CredentialRequest(operation: .use, key: context.key, credentialRevision: nil,
                                        evidence: evidence, tool: .fly, flyContext: context)
    #expect(GateConfiguration().decision(for: request) == .allow)
}
