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
        #expect(CloudSessionContext.classify(["unreviewed-command"], tool: tool) == .unknown)
        #expect(!redactedAuthorizationArguments(tool: tool.rawValue, arguments: ["login", "fixture-code"]).contains("fixture-code"))
    }
}

@Test(arguments: [
    (CredentialTool.az, ["group", "list"], ["group", "delete", "--name", "demo"], ["account", "get-access-token"]),
    (.doctl, ["kubernetes", "cluster", "get", "demo"], ["compute", "droplet", "delete", "123"], ["registry", "docker-config"]),
    (.firebase, ["projects:list"], ["deploy", "--only", "functions"], ["functions:secrets:access", "key"]),
    (.railway, ["status", "--json"], ["variables", "set", "PORT=443"], ["variables", "list", "--json"]),
    (.supabase, ["functions", "list", "--remote=demo"], ["functions", "deploy", "hello"], ["projects", "api-keys", "--reveal"]),
    (.vercel, ["whoami"], ["deploy", "--prod"], ["project", "token", "demo"]),
])
func cloudCredentialUseRecognizesReviewedArgumentShapes(tool: CredentialTool, read: [String], write: [String], disclose: [String]) {
    for (args, expected) in [(read, SecretGateRequestClassification.readOnly), (write, .mutating), (disclose, .secretDump)] {
        #expect(CloudSessionContext.classify(args, tool: tool) == expected)
        #expect(CloudSessionContext.classify(args + ["--unreviewed"], tool: tool) == .unknown)
        #expect(CloudSessionContext.classify([args.joined(separator: " ")], tool: tool) == (args.count == 1 ? expected : .unknown))
    }
}

@Test func cloudPoliciesRejectAmbiguousOperands() {
    #expect(CloudCommandPolicy.supabase.classify(["functions", "list", "--remote=postgres://example"]) == .unknown)
    #expect(CloudCommandPolicy.vercel.classify(["project", "rm", "--help"]) == .unknown)
    #expect(CloudCommandPolicy.railway.classify(["variable", "set", "--unsafe=true"]) == .unknown)
    #expect(CloudCommandPolicy.google.classify(["projects", "list", "--limit=5"]) == .readOnly)
    #expect(CloudCommandPolicy.google.classify(["projects", "list", "--limit=lots"]) == .unknown)
    #expect(CloudCommandPolicy.google.classify(["secrets", "versions", "access", "2", "--secret", "test"]) == .secretDump)
    #expect(CloudCommandPolicy.cloudflare.classify(["dns", "records", "list"]) == .readOnly)
    #expect(CloudCommandPolicy.cloudflare.classify(["dns", "records", "delete", "demo"]) == .mutating)
    #expect(CloudCommandPolicy.cloudflare.classify(["accounts", "tokens", "roll", "demo"]) == .secretDump)
    #expect(CloudCommandPolicy.cloudflare.classify(["accounts", "tokens", "future", "demo"]) == .unknown)
}
