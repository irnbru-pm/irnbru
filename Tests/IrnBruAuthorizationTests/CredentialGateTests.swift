import Foundation
import Testing
@testable import IrnBruAuthorization

@Test func credentialGatesMatchInventoryIdentities() throws {
    let pairs: [(CredentialTool, String, String)] = [
        (.gh, "GH_TOKEN_EXAMPLE_ORG_ALICE", "GH_TOKEN_EXAMPLE_ORG_ALICE"),
        (.cf, "CF_OAUTH_646576", "dev"),
        (.gcloud, GcloudContext.key(for: "user@example.org"), "user@example.org"),
        (.hog, try CloudSessionContext(profile: "eu.posthog.com.7").key(for: .hog), "eu.posthog.com.7"),
        (.keyring, "service/account", "service/account"),
    ] + (try [CredentialTool.doctl, .vercel, .supabase].map {
        ($0, try CloudSessionContext(profile: "dev").key(for: $0), "dev")
    })
    for (tool, key, profile) in pairs {
        let id = try tool.credentialGate(key: key)
        #expect(id == tool.gateID(profile: profile))
        #expect(CredentialTool.allCases.filter { $0.ownsCredentialGate(id) } == [tool])
        #expect(!tool.ownsCredentialGate(tool.rawValue))
    }
    for tool in [CredentialTool.az, .firebase, .fly, .railway] {
        #expect(!tool.hasCredentialGates)
    }
}

@Test func awsRolesSharingSourceHaveIndependentLauncherRules() throws {
    let config = """
    [profile dev]
    role_arn = arn:aws:iam::123456789012:role/developer
    source_profile = default
    [profile prod]
    role_arn = arn:aws:iam::123456789012:role/production
    source_profile = default
    """
    let source = try AWSProfiles.key("default")
    func scope(_ name: String) throws -> String {
        let chain = try AWSProfileChain.parse(config, selectedProfile: name, storedProfiles: ["default"])
        #expect(chain.profiles.first?.name == "default")
        return try CredentialTool.aws.credentialGate(key: source, awsChain: chain)
    }
    let dev = try scope("dev"), prod = try scope("prod")
    #expect(dev == "aws/dev")
    #expect(prod == "aws/prod")
    #expect(throws: AuthorizationFailure.self) { try CredentialTool.aws.credentialGate(key: source) }
    var settings = LauncherSettings()
    var prefs = LauncherPreferences(name: "Editor", path: "/Editor")
    prefs.listedTools = [dev]
    settings.launchers["editor"] = prefs
    let rule = LauncherRule(access: .fullExceptSecretDumps, runtime: .hardened)
    settings.captureEnrollmentPolicies(previous: LauncherSettings()) { _ in rule }
    let policy = GateConfiguration()
    #expect(policy.includingEnrollments(in: settings, gate: dev).launchers["editor"] == rule)
    #expect(policy.includingEnrollments(in: settings, gate: prod).launchers.isEmpty)

    let process = try ProcessExecution.capture(getpid())
    let editor = VerifiedLauncher(execution: process, identifier: "editor", requirement: "editor", runtime: .hardened, name: "Editor")
    for profile in ["dev", "prod"] {
        let chain = try AWSProfileChain.parse(config, selectedProfile: profile, storedProfiles: ["default"])
        var evidence = ExecutionEvidence(kind: .aws, target: process, targetCodeHash: Data(), ancestors: [],
            launchers: [editor], arguments: ["s3", "rm", "s3://bucket/key"], workingDirectory: "/")
        evidence.settings = settings
        let request = try CredentialRequest(operation: .use, key: source, credentialRevision: UUID(),
            evidence: evidence, tool: .aws, awsChain: chain)
        #expect(request.awsProfileDisplayName == "\(profile) (source: default)")
        let id = try request.tool.credentialGate(key: request.key, awsChain: chain)
        let gate = policy.includingEnrollments(in: settings, gate: id)
        #expect(gate.decision(for: request) == (profile == "dev" ? .allow : .approvalRequired))
    }
}

@Test func approvalUsesVerifiedBundleNameRatherThanExecutableName() throws {
    let process = try ProcessExecution.capture(getpid())
    var launcher = VerifiedLauncher(execution: process, identifier: "com.example.rex.server",
                                    requirement: "rex", runtime: .hardened, name: "rex")
    #expect(launcher.name == "rex")
    launcher.bundlePath = "/Applications/Rex Server.app"
    #expect(launcher.name == "Rex Server")
    let evidence = ExecutionEvidence(kind: .github, target: process, targetCodeHash: Data(), ancestors: [],
                                     launchers: [launcher], arguments: ["auth", "token"], workingDirectory: "/")
    let request = try CredentialRequest(operation: .use, key: "GH_TOKEN_GITHUB_COM_EXAMPLE",
                                        credentialRevision: UUID(), evidence: evidence)
    let result = GateConfiguration(defaultAccess: .readOnly).evaluation(for: request)
    #expect(result.decision == .approvalRequired)
    #expect(result.reason?.contains("Rex Server (com.example.rex.server) uses Default Policy") == true)
    #expect(launcher.requirement == "rex")
    #expect(launcher.execution == process)
}
