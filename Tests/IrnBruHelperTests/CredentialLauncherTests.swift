import Foundation
import Testing
@testable import IrnBruAuthorization
@testable import IrnBruHelper

@Test @MainActor func keyringLauncherCannotReadSiblingSecretsOrReplayEdits() throws {
    let helper = ToolApprovals(tool: .keyring)
    defer { helper.cancelAll() }
    let process = try ProcessExecution.capture(getpid())
    let launcher = VerifiedLauncher(execution: process, identifier: "editor", requirement: "editor", runtime: .hardened, name: "Editor")
    var settings = LauncherSettings()
    settings.launchers["editor"] = LauncherPreferences(name: "Editor", path: "")
    let dev = "keyring/cloud/dev"
    settings.addReference("editor", to: dev)
    settings.captureEnrollmentPolicies(previous: LauncherSettings()) { _ in
        LauncherRule(access: .fullIncludingSecretDumps, runtime: .hardened)
    }
    let devPolicy = helper.gatePolicy(dev, in: settings)
    let edit = GateEdit(revision: devPolicy.revision, launcher: nil, rule: devPolicy.defaultRule)
    for (service, account) in [("cloud", "dev"), ("cloud", "prod"), ("other", "dev")] {
        var evidence = ExecutionEvidence(kind: .keyring, target: process, targetCodeHash: Data(), ancestors: [],
            launchers: [launcher], arguments: ["get", service, account], workingDirectory: "/")
        evidence.settings = settings
        let request = try CredentialRequest(operation: .use, key: service + "/" + account, credentialRevision: UUID(),
            evidence: evidence, tool: .keyring)
        let id = try request.tool.credentialGate(key: request.key)
        let policy = helper.gatePolicy(id, in: settings)
        if id == dev {
            #expect(policy.decision(for: request) == .allow)
            #expect(try edit.applying(to: policy).launchers == policy.launchers)
        } else {
            #expect(policy.decision(for: request) == .approvalRequired)
            #expect(throws: AuthorizationFailure.self) { try edit.applying(to: policy) }
        }
    }
}

@Test @MainActor func eachCredentialKeepsItsOwnDefaultAndEnrollmentRevision() {
    for tool in CredentialTool.allCases where tool.hasCredentialGates {
        let helper = ToolApprovals(tool: tool)
        defer { helper.cancelAll() }
        let names = tool == .hog ? ["us.posthog.com.42", "eu.posthog.com.42"] : tool == .keyring ? ["svc/dev", "svc/prod"] : tool == .gh ? ["GH_TOKEN_DEV", "GH_TOKEN_PROD"] : ["dev", "prod"]
        let dev = tool.gateID(profile: names[0]), prod = tool.gateID(profile: names[1])
        var settings = LauncherSettings()
        settings.launchers["editor"] = LauncherPreferences(name: "Editor", path: "")
        settings.addReference("editor", to: dev)
        settings.addReference("editor", to: prod)
        settings.captureEnrollmentPolicies(previous: LauncherSettings()) { id in
            LauncherRule(access: id == dev ? .fullExceptSecretDumps : .noAccess, runtime: .hardened)
        }
        let policies = helper.policies(in: settings)
        #expect(policies[dev]?.revision != policies[prod]?.revision)
        #expect(helper.gatePolicy(dev, in: settings).launchers["editor"]?.access == .fullExceptSecretDumps)
        settings.removeReference("editor", from: dev, hasOtherRule: false)
        #expect(helper.gatePolicy(dev, in: settings).launchers.isEmpty)
        #expect(helper.gatePolicy(prod, in: settings).launchers["editor"]?.access == .noAccess)
    }
}
