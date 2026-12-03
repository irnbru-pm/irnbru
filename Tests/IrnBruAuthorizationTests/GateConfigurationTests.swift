import Foundation
import Testing
@testable import IrnBruAuthorization

@Test func enrolledPoliciesCopyBothBoundariesOncePerTool() throws {
    var settings = LauncherSettings()
    var gh = GateConfiguration(defaultAccess: .readOnly, defaultDenial: .fullIncludingSecretDumps)
    let original = gh.defaultRule
    var prefs = LauncherPreferences(name: "ChatGPT", path: "/ChatGPT")
    prefs.listedTools = ["gh"]
    settings.launchers["chatgpt"] = prefs
    settings.captureEnrollmentPolicies(previous: LauncherSettings()) { _ in gh.defaultRule }
    gh.defaultAccess = .noAccess
    gh.defaultDenial = nil
    let previous = settings
    settings.addReference("chatgpt", to: "aws")
    settings.launchers["claude"] = prefs
    let aws = GateConfiguration(defaultAccess: .fullExceptSecretDumps)
    settings.captureEnrollmentPolicies(previous: previous) { $0 == "aws" ? aws.defaultRule : gh.defaultRule }
    let saved = try JSONDecoder().decode(LauncherSettings.self, from: JSONEncoder().encode(settings))
    let effective = gh.includingEnrollments(in: saved, gate: "gh")
    #expect(effective.launchers == ["chatgpt": original, "claude": gh.defaultRule])
    #expect(aws.includingEnrollments(in: saved, gate: "aws").launchers == ["chatgpt": aws.defaultRule])
    let edit = GateEdit(revision: gh.revision, launcher: nil, rule: aws.defaultRule)
    #expect(try edit.applying(to: effective).launchers == effective.launchers)
}

@Test func nestedHelperUsesExplicitRowThenEndorsementThenDefault() throws {
    let process = try ProcessExecution.capture(getpid())
    let helper = VerifiedLauncher(execution: process, identifier: "helper", requirement: "helper", runtime: .hardened, name: "Helper")
    let parent = VerifiedLauncher(execution: process, identifier: "parent", requirement: "parent", runtime: .hardened, name: "Parent")
    var endorsement = parent
    endorsement.endorsedHelperRequirement = helper.requirement
    var config = GateConfiguration(defaultAccess: .noAccess, defaultDenial: .noAccess)
    config.launchers["parent"] = LauncherRule(access: .readOnly, runtime: .hardened)
    func decision(_ candidates: [VerifiedLauncher]) throws -> GateDecision {
        var evidence = ExecutionEvidence(kind: .github, target: process, targetCodeHash: Data([1]), ancestors: [],
                                         launchers: candidates, arguments: ["pr", "list"], workingDirectory: "/")
        var prefs = LauncherPreferences(name: parent.name, path: "")
        prefs.selectedHelpers = [helper.requirement: .init(name: helper.name, signer: nil)]
        evidence.settings.launchers[parent.requirement] = prefs
        let request = try CredentialRequest(operation: .use, key: "GH_TOKEN_TEST", credentialRevision: UUID(), evidence: evidence)
        return config.decision(for: request)
    }
    #expect(try decision([helper, parent]) == .deny)
    #expect(try decision([endorsement, helper, parent]) == .allow)
    #expect(try decision([parent]) == .allow)
    #expect(config.launchers.count == 1)
    config.launchers["helper"] = LauncherRule(access: .noAccess, runtime: .hardened)
    #expect(try decision([endorsement, helper, parent]) == .approvalRequired)
    #expect(try decision([helper, parent]) == .approvalRequired)
}

@Test func legacyUncheckedRulesCannotBeIntroduced() {
    let config = GateConfiguration(launchers: ["test": LauncherRule(access: nil, runtime: .legacyUnchecked)])
    #expect(throws: (any Error).self) { try config.validate() }
}

@Test func libraryValidationExceptionFollowsTheLauncherChoice() throws {
    let process = try ProcessExecution.capture(getpid())
    let launcher = VerifiedLauncher(execution: process, identifier: "app", requirement: "app", runtime: .hardenedWithLibraryValidationDisabled, name: "App")
    var evidence = ExecutionEvidence(kind: .github, target: process, targetCodeHash: Data(), ancestors: [], launchers: [launcher], arguments: ["pr", "list"], workingDirectory: "/")
    func decide(_ policy: GateConfiguration) throws -> GateDecision {
        try policy.decision(for: CredentialRequest(operation: .use, key: "GH_TOKEN_TEST", credentialRevision: UUID(), evidence: evidence))
    }
    let ordinary = GateConfiguration()
    let legacy = GateConfiguration(launchers: ["app": LauncherRule(access: .readOnly, runtime: .hardenedAllowingLibraryValidationDisabled)])
    #expect(try decide(ordinary) == .approvalRequired)
    #expect(try decide(legacy) == .allow)
    evidence.settings.launchers["app"] = LauncherPreferences(name: "App", path: "/Applications/App.app")
    evidence.settings.launchers["app"]?.allowLibraryValidationDisabled = false
    #expect(evidence.admitsApprovalWindow(launcher, legacyRule: legacy.launchers["app"]))
    #expect(try decide(legacy) == .approvalRequired)
    evidence.settings.launchers["app"]?.allowLibraryValidationDisabled = true
    #expect(try decide(ordinary) == .allow)
    #expect(try decide(GateConfiguration(defaultDenial: .noAccess)) == .deny)
    let edit = GateEdit(revision: ordinary.revision, launcher: "app", rule: LauncherRule(access: .readOnly, runtime: .hardenedAllowingLibraryValidationDisabled))
    #expect(try edit.applying(to: ordinary).launchers["app"]?.runtime == .hardened)
}

@Test func windowExceptionRequiresVerifiedLiveAncestryAndHardenedRuntime() throws {
    let process = try ProcessExecution.capture(getpid())
    for posture: LauncherRuntimeProtection in [.hardenedRuntimeMissing, .unsafeEntitlements(["debug"]), .hardenedWithLibraryValidationDisabled] {
        let launcher = VerifiedLauncher(execution: process, identifier: "app", requirement: "app", runtime: posture, name: "App")
        let live = ExecutionEvidence(kind: .github, target: process, targetCodeHash: Data(), ancestors: [process],
                                     launchers: [launcher], arguments: [], workingDirectory: "/")
        #expect(live.admitsApprovalWindow(launcher, legacyRule: nil) == (posture == .hardenedWithLibraryValidationDisabled))
        #expect(!live.admitsLauncher(launcher))
        let detached = ExecutionEvidence(kind: .github, target: process, targetCodeHash: Data(), ancestors: [],
                                         launchers: [], arguments: [], workingDirectory: "/")
        #expect(!detached.admitsApprovalWindow(launcher, legacyRule: nil))
    }
}

@Test func readOnlyPromptExplainsTheSelectedIdentityAndBlockedSettings() throws {
    let process = try ProcessExecution.capture(getpid())
    let helper = VerifiedLauncher(execution: process, identifier: "com.example.cli", requirement: "helper",
                                  runtime: .hardenedWithLibraryValidationDisabled, name: "cli")
    var parent = VerifiedLauncher(execution: process, identifier: "com.example.app", requirement: "parent",
                                  runtime: .hardened, name: "Desktop")
    parent.bundlePath = "/Applications/Desktop.app"
    var evidence = ExecutionEvidence(kind: .github, target: process, targetCodeHash: Data(), ancestors: [],
                                     launchers: [helper, parent], arguments: ["pr", "list"], workingDirectory: "/")
    var prefs = LauncherPreferences(name: parent.name, path: parent.bundlePath!)
    prefs.selectedHelpers = [helper.requirement: SelectedLauncherHelper(name: "cli", signer: nil)]
    evidence.settings.launchers[parent.requirement] = prefs
    var config = GateConfiguration(defaultAccess: .noAccess)
    config.launchers[parent.requirement] = LauncherRule(access: .readOnly, runtime: .hardened)
    let request = try CredentialRequest(operation: .use, key: "GH_TOKEN_TEST", credentialRevision: UUID(), evidence: evidence)
    let result = config.evaluation(for: request)
    #expect(result.decision == .approvalRequired)
    let reason = try #require(result.reason)
    #expect(reason.contains("cli (com.example.cli) uses Default Policy"))
    #expect(reason.contains("Allow this helper outside its parent bundle"))
    #expect(reason.contains("Its launcher policy requires library validation"))

    config.launchers[helper.requirement] = LauncherRule(access: .readOnly, runtime: .hardenedAllowingLibraryValidationDisabled)
    #expect(config.evaluation(for: request).decision == .allow)
    #expect(config.evaluation(for: request).reason == nil)
}

@Test func ambiguousLegacyBundleRuleKeepsDenialsAndRequiresReviewForGrants() throws {
    let process = try ProcessExecution.capture(getpid())
    let helper = VerifiedLauncher(execution: process, identifier: "vendor.helper", requirement: "bundled Agent",
                                  runtime: .hardened, name: "Agent", legacyRequirement: "shared signer")
    let evidence = ExecutionEvidence(kind: .github, target: process, targetCodeHash: Data(), ancestors: [],
                                     launchers: [helper], arguments: ["pr", "list"], workingDirectory: "/")
    let request = try CredentialRequest(operation: .use, key: "GH_TOKEN_TEST", credentialRevision: UUID(), evidence: evidence)
    let allow = LauncherRule(access: .readOnly, runtime: .hardened)
    var gate = GateConfiguration(defaultAccess: .readOnly, launchers: ["shared signer": allow], legacyLauncherKeys: ["shared signer"])
    #expect(gate.decision(for: request) == .approvalRequired)
    gate.launchers["shared signer"]?.denial = .noAccess
    #expect(gate.decision(for: request) == .deny)
    gate.launchers[helper.requirement] = allow
    #expect(gate.decision(for: request) == .allow)
}

@Test func endorsedHelperRequiresItsOwnConfirmedRuntimeException() throws {
    let process = try ProcessExecution.capture(getpid())
    var prefs = LauncherPreferences(name: "Parent", path: "")
    prefs.allowLibraryValidationDisabled = true
    prefs.selectedHelpers = ["agent": .init(name: "Agent", signer: nil), "sibling": .init(name: "Sibling", signer: nil)]
    for runtime: LauncherRuntimeProtection in [.hardenedWithLibraryValidationDisabled, .hardenedRuntimeMissing,
                                              .unsafeEntitlements(["debug"]), .missingRuntimeWithEntitlements(["debug"])] {
        prefs.selectedHelpers?["agent"]?.approvedException = runtime
        let saved = try JSONDecoder().decode(LauncherPreferences.self, from: JSONEncoder().encode(prefs))
        for key in ["agent", "sibling"] {
            var launcher = VerifiedLauncher(execution: process, identifier: "parent", requirement: "parent", runtime: runtime, name: "Parent")
            launcher.endorsedHelperRequirement = key
            var evidence = ExecutionEvidence(kind: .github, target: process, targetCodeHash: Data(), ancestors: [process],
                                             launchers: [launcher], arguments: [], workingDirectory: "/")
            evidence.settings.launchers["parent"] = saved
            #expect(evidence.admitsLauncher(launcher) == (key == "agent"))
            #expect(evidence.admitsApprovalWindow(launcher, legacyRule: nil) == (key == "agent" && runtime.allowsSecretGateAccess))
            evidence.settings.launchers["parent"]?.selectedHelpers?[key]?.approvedException = .unsafeEntitlements(["other"])
            #expect(!evidence.admitsLauncher(launcher))
        }
    }
}

@Test func denialExplainsTheMatchedRuleAndCommandWithoutItsArguments() throws {
    let process = try ProcessExecution.capture(getpid())
    let launcher = VerifiedLauncher(execution: process, identifier: "terminal", requirement: "app", runtime: .hardened, name: "Terminal")
    let evidence = ExecutionEvidence(kind: .aws, target: process, targetCodeHash: Data(), ancestors: [],
        launchers: [launcher], arguments: ["s3", "cp", "private-file", "s3://private-bucket/key", "--unreviewed", "private-option-value"], workingDirectory: "/")
    let chain = try AWSProfileChain.parse("", selectedProfile: "default")
    let request = try CredentialRequest(operation: .use, key: AWSProfiles.key("default"), credentialRevision: UUID(), evidence: evidence, tool: .aws, awsChain: chain)
    var gate = GateConfiguration(defaultDenial: .unknownOnly)
    let result = gate.evaluation(for: request)
    #expect(result.decision == .deny)
    let reason = try #require(result.reason)
    #expect(reason.contains("aws s3 cp"))
    #expect(reason.contains("Default Policy denies unknown operations"))
    #expect(reason.contains("AWS CLI → Execution Control"))
    #expect(!reason.contains("private-"))
    gate.launchers["app"] = LauncherRule(access: nil, denial: .noAccess, runtime: .hardened)
    #expect(gate.evaluation(for: request).reason?.contains("Terminal denies all operations") == true)
}

@Test func diagnosticCommandPathsExcludeArbitraryOperands() {
    #expect(CloudCommandPolicy.azure.diagnosticCommand(["group", "show", "--name", "private-group"], executable: "az") == "az group show")
    #expect(CloudCommandPolicy.azure.diagnosticCommand(["private-command"], executable: "az") == nil)
    #expect(ghDiagnosticCommand(["-R", "private-repo", "api", "private-endpoint"]) == "gh api")
    #expect(ghDiagnosticCommand(["pr", "view", "private-id"]) == "gh pr view")
    #expect(ghDiagnosticCommand(["browse", "private-path"]) == "gh browse")
    #expect(ghDiagnosticCommand(["private-command", "private-value"]) == nil)
    #expect(AWSInvocation.diagnosticCommand(["--profile", "private-profile", "s3", "private-operation"]) == nil)
}

@Test func unknownAWSHistoryExplainsTheFirstUnreviewedArgumentWithoutItsValue() throws {
    let process = try ProcessExecution.capture(getpid())
    let chain = try AWSProfileChain.parse("", selectedProfile: "default")
    let upload = ["s3", "cp", "private-file", "s3://private-destination"]
    for (args, reason) in [
        (upload + ["--endpoint-url=https://private-endpoint"], "--endpoint-url overrides the service endpoint"),
        (upload + ["--debug"], "--debug enables detailed AWS request logging"),
        (upload + ["--content-type", "file://private-file"], "reads an argument from a file"),
        (upload + ["--cache-control"], "Supply a value for --cache-control"),
        (upload + ["--private-flag=private-value"], "An option in this invocation has no reviewed rule"),
        (["s3", "private-operation"], "could not identify a reviewed command"),
    ] {
        let evidence = ExecutionEvidence(kind: .aws, target: process, targetCodeHash: Data(),
            ancestors: [], launchers: [], arguments: args, workingDirectory: "/")
        let request = try CredentialRequest(operation: .use, key: AWSProfiles.key("default"), credentialRevision: UUID(),
            evidence: evidence, tool: .aws, awsChain: chain)
        let blocked = GateConfiguration(defaultDenial: .unknownOnly).evaluation(for: request)
        #expect(blocked.decision == .deny)
        let message = try #require(blocked.reason)
        #expect(message.contains(reason))
        #expect(!message.contains("private-"))
    }
}

@Test func sharedToolPolicyPreservesIndividualDenial() throws {
    let process = try ProcessExecution.capture(getpid())
    let launcher = VerifiedLauncher(execution: process, identifier: "node", requirement: "bru-tool:node",
        runtime: .hardened, name: "node", individualToolKey: "original signer")
    let evidence = ExecutionEvidence(kind: .github, target: process, targetCodeHash: Data(), ancestors: [],
                                    launchers: [launcher], arguments: ["pr", "list"], workingDirectory: "/")
    let request = try CredentialRequest(operation: .use, key: "GH_TOKEN_TEST", credentialRevision: UUID(), evidence: evidence)
    var gate = GateConfiguration()
    gate.launchers[launcher.requirement] = LauncherRule(access: .readOnly, runtime: .hardened)
    gate.launchers["original signer"] = LauncherRule(access: .noAccess, runtime: .hardened)
    #expect(gate.decision(for: request) == .approvalRequired)
    gate.launchers["original signer"]?.denial = .noAccess
    #expect(gate.decision(for: request) == .deny)
}

@Test func launcherSealFailureRequiresExplainedReviewEvenWithAnAllowedAncestor() throws {
    let process = try ProcessExecution.capture(getpid())
    let launcher = VerifiedLauncher(execution: process, identifier: "ancestor", requirement: "ancestor", runtime: .hardened, name: "Ancestor")
    var evidence = ExecutionEvidence(kind: .github, target: process, targetCodeHash: Data([1]), ancestors: [process],
                                     launchers: [launcher], arguments: ["pr", "list"], workingDirectory: "/")
    let reason = "macOS could not verify that the helper is sealed by its parent app."
    evidence.launcherVerificationFailure = reason
    let request = try CredentialRequest(operation: .use, key: "GH_TOKEN_TEST", credentialRevision: UUID(), evidence: evidence)
    var config = GateConfiguration(defaultAccess: .readOnly)
    config.launchers[launcher.requirement] = LauncherRule(access: .readOnly, runtime: .hardened)
    #expect(config.evaluation(for: request).decision == .approvalRequired)
    #expect(config.evaluation(for: request).reason == reason)
    #expect(!evidence.admitsApprovalWindow(launcher, legacyRule: nil))
    config.launchers[launcher.requirement]?.denial = .noAccess
    #expect(config.decision(for: request) == .deny)
}
