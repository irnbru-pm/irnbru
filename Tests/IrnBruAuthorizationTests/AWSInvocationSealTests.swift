import Foundation
import Security
import Synchronization
import Testing
@testable import IrnBruAuthorization

// Use real Apple-signed apps and count calls immediately before entering Security.
@Test func awsChecksEachSealedExecutableOncePerInvocation() async throws {
    let calls = Mutex<[String: Int]>([:])
    let apps = ["Calculator", "TextEdit"]
    try await AWSInvocationSeals.$observeCall.withValue({ file in
        calls.withLock { $0[file.lastPathComponent, default: 0] += 1 }
    }) {
        for invocation in 1...2 {
            let seals = AWSInvocationSeals()
            try await withThrowingTaskGroup(of: Void.self) { group in
                for _ in 0..<6 {
                    for name in apps {
                        group.addTask {
                            let bundle = URL(fileURLWithPath: "/System/Applications/\(name).app")
                            let file = bundle.appendingPathComponent("Contents/MacOS/\(name)")
                            var code: SecStaticCode?
                            try #require(SecStaticCodeCreateWithPath(bundle as CFURL, [], &code) == errSecSuccess)
                            let parent = try #require(code)
                            #expect(sealed(parent, resource: file, seals: seals))
                        }
                    }
                }
                try await group.waitForAll()
            }
            #expect(calls.withLock { $0 } == ["Calculator": invocation, "TextEdit": invocation])
        }
    }
}

// Set this to the credential subprocess of a managed command waiting for approval.
// Observe its real ancestry without requesting credentials or answering the prompt.
@Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_TEST_AWS_CREDENTIAL_PID"] != nil))
func awsLiveInvocationSealCount() async throws {
    let pid = try #require(ProcessInfo.processInfo.environment["IRNBRU_TEST_AWS_CREDENTIAL_PID"].flatMap(Int32.init))
    let client = try ProcessExecution.capture(pid)
    let ancestors = try ExecutionEvidence.originalAncestors(of: client)
    try #require(ancestors.count >= 2)
    let target = ancestors[0], launcher = ancestors[1]
    try #require(ProcessExecution.isManagedAWSLauncherPath(launcher.path, for: target.path))
    try #require(client.path == launcher.path)
    let calls = Mutex<[URL: Int]>([:])
    try await AWSInvocationSeals.$observeCall.withValue({ file in
        calls.withLock { $0[file, default: 0] += 1 }
    }) {
        // The test runner has no helper Keychain entitlement. Exercise the
        // real ancestry and seal code with isolated launcher settings.
        let settings = LauncherSettings(allowShellIntermediaries: true)
        for invocation in 1...2 {
            let seals = AWSInvocationSeals()
            for process in [launcher, client] {
                _ = try ExecutionEvidence.ancestry(of: process, kind: .awsLauncher, settings: settings, seals: seals)
            }
            for _ in 0..<6 {
                async let check = ExecutionEvidence.ancestry(of: target, kind: .aws, settings: settings, seals: seals)
                _ = try ExecutionEvidence.ancestry(of: launcher, kind: .awsLauncher, settings: settings, seals: seals)
                _ = try await check
            }
            let counts = calls.withLock { Array($0.values) }
            print("AWS seal calls after invocation \(invocation): \(counts)")
            #expect(!counts.isEmpty && counts.allSatisfy { $0 == invocation })
        }
    }
}

@Test func awsRejectsReplacedExecutableWithinInvocation() throws {
    let manager = FileManager.default
    let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try manager.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: folder) }
    let app = folder.appendingPathComponent("Calculator.app")
    try manager.copyItem(at: URL(fileURLWithPath: "/System/Applications/Calculator.app"), to: app)
    let file = app.appendingPathComponent("Contents/MacOS/Calculator")
    var code: SecStaticCode?
    try #require(SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess)
    let parent = try #require(code)
    let seals = AWSInvocationSeals()
    let calls = Mutex(0)
    try AWSInvocationSeals.$observeCall.withValue({ _ in calls.withLock { $0 += 1 } }) {
        try #require(sealed(parent, resource: file, seals: seals))
        try Data("changed".utf8).write(to: file, options: .atomic)
        #expect(!sealed(parent, resource: file, seals: seals))
        #expect(calls.withLock { $0 } == 1)
    }
}
