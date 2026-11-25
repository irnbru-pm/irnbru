import Foundation
import Testing
@testable import IrnBruAuthorization

@Test func cloudProfilesAndGateDecisions() throws {
    let proc = try ProcessExecution.capture(getpid())
    let launcher = VerifiedLauncher(execution: proc, identifier: "launcher", requirement: "launcher", runtime: .hardened, name: "Launcher")
    for (tool, kind, profile, read, reveal) in [
        (CredentialTool.az, ManagedTarget.az, "AzureCloud", ["group", "list"], ["account", "get-access-token"]),
        (.doctl, .doctl, "work", ["account", "get"], ["auth", "token"]),
        (.supabase, .supabase, "supabase", ["projects", "list"], ["projects", "api-keys"]),
        (.railway, .railway, "default", ["whoami"], ["variables"])
    ] {
        let context = CloudSessionContext(profile: profile)
        let key = try context.key(for: tool)
        #expect(CloudSessionContext.profile(forKey: key) == profile)
        func request(_ args: [String], kind: ManagedTarget) throws -> CredentialRequest {
            let evidence = ExecutionEvidence(kind: kind, target: proc, targetCodeHash: Data([1]), ancestors: [], launchers: [launcher], arguments: args, workingDirectory: "/")
            return try CredentialRequest(operation: .use, key: key, credentialRevision: nil, evidence: evidence, tool: tool, cloudContext: context)
        }
        if tool == .supabase || tool == .railway {
            #expect(try request(read, kind: kind).context.contains(tool.title))
        }
        #expect(try GateConfiguration(defaultAccess: .readOnly).decision(for: request(read, kind: kind)) == .allow)
        #expect(try GateConfiguration(defaultAccess: .fullExceptSecretDumps).decision(for: request(reveal, kind: kind)) == .approvalRequired)
        #expect(try request(read + ["--custom"], kind: kind).classification == .unknown)
        #expect(throws: (any Error).self) { try request(read, kind: .cf) }
        #expect(!redactedAuthorizationArguments(tool: tool.rawValue, arguments: read + ["fixture-secret"]).contains("fixture-secret"))
    }
}

@Test func protectedDeploymentToolProfiles() throws {
    for tool in [CredentialTool.vercel, .firebase, .supabase, .railway] {
        let profile = CloudSessionContext(profile: "default")
        #expect(CloudSessionContext.profile(forKey: try profile.key(for: tool)) == "default")
        #expect(throws: AuthorizationFailure.self) { try CloudSessionContext(profile: "../outside").key(for: tool) }
        #expect(CloudSessionContext.classify(["deploy"], tool: tool) == .unknown)
        #expect(!redactedAuthorizationArguments(tool: tool.rawValue, arguments: ["login", "fixture-code"]).contains("fixture-code"))
    }
}
