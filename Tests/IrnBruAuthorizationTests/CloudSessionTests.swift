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

@Test func ordinaryCloudOptionsKeepTheUnderlyingAccessLevel() {
    let cases: [(CloudCommandPolicy, [String], SecretGateRequestClassification)] = [
        (.azure, ["group", "exists", "-g", "production", "-o", "tsv"], .readOnly),
        (.digitalOcean, ["compute", "domain", "records", "ls", "example.com", "-o", "json"], .readOnly),
        (.railway, ["deployment", "list", "--environment", "prod", "-s", "web", "--limit", "5"], .readOnly),
        (.firebase, ["hosting:channel:list", "--site", "demo", "-P", "preview"], .readOnly),
        (.google, ["iam", "service-accounts", "list", "--project", "demo", "--limit", "5"], .readOnly),
        (.azure, ["group", "show", "-n", "production", "--only-show-errors", "-o", "table"], .readOnly),
        (.azure, ["group", "show", "--output=json", "-n", "production", "--query", "id"], .readOnly),
        (.azure, ["account", "get-access-token", "--output=json"], .secretDump),
        (.digitalOcean, ["account", "get", "--context", "work", "--format", "Email", "--no-header"], .readOnly),
        (.digitalOcean, ["databases", "connection", "db1", "--show"], .secretDump),
        (.firebase, ["deploy", "--project", "staging", "--only", "hosting", "--non-interactive"], .mutating),
        (.firebase, ["functions:secrets:access", "KEY", "-P", "prod", "--json"], .secretDump),
        (.railway, ["deployment", "list", "--limit=10", "--json"], .readOnly),
        (.railway, ["vars", "list", "--json"], .secretDump),
        (.supabase, ["branches", "list", "--output-format", "json", "--project-ref", "demo"], .readOnly),
        (.supabase, ["projects", "api-keys", "--output", "json", "--reveal"], .secretDump),
        (.vercel, ["list", "website", "--scope=team"], .readOnly),
        (.vercel, ["deploy", "--prod", "-S", "team"], .mutating),
        (.vercel, ["env", "pull", "--scope", "team"], .secretDump),
        (.cloudflare, ["dns", "records", "list", "-z", String(repeating: "a", count: 32), "--page", "2", "--profile", "Work"], .readOnly),
        (.cloudflare, ["accounts", "tokens", "roll", "abc", "--profile", "Work"], .secretDump),
        (.google, ["compute", "instances", "list", "--project=my-project", "--limit=5"], .readOnly),
        (.google, ["projects", "list", "--limit", "5", "--format", "value(projectId)"], .readOnly),
        (.fly, ["machines", "list", "-a", "demo", "--json"], .readOnly),
    ]
    for (policy, args, expected) in cases {
        #expect(policy.classify(args) == expected, "Unexpected classification for \(args)")
        #expect(policy.classify(args + ["--unreviewed"]) == .unknown)
    }
}

@Test func cloudModifiersRequireAReviewedCommandAndLiteralValues() {
    for (policy, args): (CloudCommandPolicy, [String]) in [
        (.azure, ["group", "show", "--name", "--only-show-errors", "production"]),
        (.digitalOcean, ["account", "get", "--api-url", "https://other.example", "--output", "json"]),
        (.firebase, ["deploy", "--config", "other.json", "--json"]),
        (.railway, ["deployment", "future", "--json"]),
        (.supabase, ["projects", "list", "--output-format="]),
        (.vercel, ["project", "remove-unknown", "--scope", "team"]),
        (.cloudflare, ["zones", "list", "--profile", "../Work"]),
        (.google, ["projects", "list", "--flags-file=settings", "--format=json"]),
        (.fly, ["status", "-a", "--json"]),
    ] {
        #expect(policy.classify(args) == .unknown, "Unexpected classification for \(args)")
    }
}

@Test func hogProjectIdentityAndPrivateArguments() throws {
    for profile in ["default", "us.posthog.com.01", "other.posthog.com.42", "eu.posthog.com.1.extra"] {
        #expect(throws: AuthorizationFailure.self) { try CloudSessionContext(profile: profile).key(for: .hog) }
    }
    let us = try CloudSessionContext(profile: "us.posthog.com.42").key(for: .hog)
    let eu = try CloudSessionContext(profile: "eu.posthog.com.42").key(for: .hog)
    #expect(us != eu)
    #expect(CredentialTool.hog.oauthService?.profileName(eu) == "eu.posthog.com.42")
    #expect(redactedAuthorizationArguments(tool: "hog", arguments: ["query", "run", "private SQL"]) == ["query", "run", "<redacted>"])
}
