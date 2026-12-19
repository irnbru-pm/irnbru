import Foundation
import Testing
@testable import IrnBruAuthorization

// Exercise the helper's credential-use dispatch and the resulting launcher decision.
@Test func shippedIsotopeGateBoundaries() throws {
    let process = try ProcessExecution.capture(getpid())
    let launcher = VerifiedLauncher(execution: process, identifier: "fixture", requirement: "fixture", runtime: .hardened, name: "Fixture")
    let chain = try AWSProfileChain.parse("", selectedProfile: "default")
    let google = GcloudContext(account: "user@example.org", project: nil, billing_project: nil, universe: "googleapis.com")
    let cases: [(CredentialTool, [String], SecretGateRequestClassification)] = [
        (.aws, ["ssm", "get-connection-status", "--target", "i-0123456789abcdef0"], .readOnly),
        (.aws, ["ec2", "stop-instances"], .mutating),
        (.aws, ["secretsmanager", "get-secret-value"], .secretDump),
        (.aws, ["ssm", "get-connection-status", "--target"], .unknown),
        (.aws, ["ssm", "get-connection-status", "--target=file://target"], .unknown),
        (.az, ["group", "list", "-o", "json"], .readOnly),
        (.az, ["group", "delete", "-n", "demo"], .mutating),
        (.az, ["account", "get-access-token"], .secretDump),
        (.cf, ["zones", "delete"], .mutating),
        (.cf, ["accounts", "tokens", "create"], .secretDump),
        (.cf, ["zones", "list", "--page", "2"], .readOnly),
        (.doctl, ["compute", "droplet", "list", "--format", "ID,Name"], .readOnly),
        (.doctl, ["compute", "droplet", "ls", "--no-header", "--format=Name,ID"], .readOnly),
        (.doctl, ["compute", "droplet", "list", "--format", "ID,Other"], .unknown),
        (.doctl, ["compute", "droplet", "delete", "123"], .mutating),
        (.doctl, ["auth", "init"], .secretDump),
        (.firebase, ["projects:list"], .readOnly),
        (.firebase, ["functions:secrets:access", "key"], .secretDump),
        (.firebase, ["deploy", "--only", "hosting"], .mutating),
        (.fly, ["apps", "list"], .readOnly),
        (.fly, ["auth", "token"], .secretDump),
        (.fly, ["secrets", "import", "-a", "example"], .mutating),
        (.fly, ["secrets", "import", "--stage", "-a", "example"], .mutating),
        (.gcloud, ["projects", "list", "--limit=5"], .readOnly),
        (.gcloud, ["services", "enable", "service"], .mutating),
        (.gcloud, ["secrets", "versions", "access", "latest", "--secret", "example"], .secretDump),
        (.gh, ["repo", "view"], .readOnly),
        (.gh, ["pr", "merge"], .mutating),
        (.gh, ["auth", "token"], .secretDump),
        (.gh, ["pr", "checkout", "123"], .localWrite),
        (.gh, ["fixture-unknown"], .unknown),
        (.keyring, ["get", "fixture", "account"], .secretDump),
        (.railway, ["whoami"], .readOnly),
        (.railway, ["run", "npm", "test"], .secretDump),
        (.railway, ["run", "--", "npm", "test", "--silent"], .secretDump),
        (.railway, ["variables", "rm", "KEY"], .mutating),
        (.railway, ["var", "remove", "KEY"], .mutating),
        (.railway, ["service", "status", "--json"], .mutating),
        (.railway, ["volume", "list"], .mutating),
        (.railway, ["deploy"], .mutating),
        (.railway, ["deploy", "-t", "postgres", "-v", "KEY=value"], .mutating),
        (.supabase, ["inspect", "db", "index-stats", "--remote"], .readOnly),
        (.supabase, ["inspect", "db", "index-stats", "--remote=https://other.example"], .unknown),
        (.hog, ["auth", "status"], .readOnly),
        (.hog, ["whoami", "-o", "json"], .readOnly),
        (.hog, ["auth", "logout"], .mutating),
        (.hog, ["auth", "status", "--host", "https://other.example"], .unknown),
        (.hog, ["query", "run", "select 1"], .unknown),
        (.hog, ["api", "access"], .unknown),
        (.supabase, ["db", "push"], .mutating),
        (.supabase, ["status"], .secretDump),
        (.vercel, ["list"], .readOnly),
        (.vercel, ["deploy", "--prod"], .mutating),
        (.vercel, ["env", "pull", "--scope", "team"], .secretDump),
    ]
    #expect(Set(cases.map { $0.0 }) == Set(CredentialTool.allCases.filter { $0.packageName != nil }))

    for (tool, args, expected) in cases {
        let session = CloudSessionContext(profile: tool == .az ? "AzureCloud" : tool == .hog ? "us.posthog.com.42" : "default")
        let fly = FlyContext(app: nil, command: "flyctl " + args.prefix(2).joined(separator: " "))
        let cfCommand = args.prefix { !$0.hasPrefix("-") }.joined(separator: " ")
        let cloudflare = CloudflareContext(profile: "work", account: "", zone: "", operation: cfCommand)
        let key: String
        switch tool {
        case .aws: key = try AWSProfiles.key("default")
        case .gh: key = "GH_TOKEN_WORK"
        case .cf: key = cloudflare.key
        case .gcloud: key = GcloudContext.key(for: google.account)
        case .fly: key = fly.key
        case .keyring: key = "fixture/account"
        default: key = try session.key(for: tool)
        }
        let target = try #require(ManagedTarget(rawValue: tool == .gh ? "github" : tool.rawValue))
        let evidence = ExecutionEvidence(kind: target, target: process, targetCodeHash: Data([1]), ancestors: [],
                                         launchers: [launcher], arguments: args, workingDirectory: "/")
        let request = try CredentialRequest(operation: .use, key: key, credentialRevision: nil, evidence: evidence, tool: tool,
                                            awsChain: tool == .aws ? chain : nil, gcloudContext: google, cfContext: cloudflare,
                                            flyContext: fly, cloudContext: session)
        #expect(request.classification == expected, "\(tool) \(args)")
        try checkSavedBoundaries(tool: tool, request: request, expected: expected, launcher: launcher)
        for (access, permitted): (SecretGateProtection, [SecretGateRequestClassification]) in [
            (.noAccess, []), (.readOnly, [.readOnly]), (.readOnlyAndLocalWrites, [.readOnly, .localWrite]),
            (.fullExceptSecretDumps, [.readOnly, .localWrite, .mutating]),
            (.fullIncludingSecretDumps, [.readOnly, .localWrite, .mutating, .secretDump]),
        ] {
            let decision = GateConfiguration(defaultAccess: access).decision(for: request)
            #expect(decision == (permitted.contains(expected) ? .allow : .approvalRequired), "\(tool) \(args) at \(access)")
        }
        #expect(GateConfiguration(defaultAccess: .fullIncludingSecretDumps, defaultDenial: .noAccess).decision(for: request) == .deny)
    }
    #expect(FlyContext(app: nil, command: "flyctl deploy").classify(["secrets", "import"]) == .unknown)
}

// Walk the boundaries offered by the control, serialize the rule, then ask
// the helper's decision code. Derive expectations from the fixture, never
// from the classifier result or the production allows/denies functions.
private func checkSavedBoundaries(tool: CredentialTool, request: CredentialRequest,
                                  expected: SecretGateRequestClassification, launcher: VerifiedLauncher) throws {
    let gate = try #require(GatePolicyTool(rawValue: tool.rawValue))
    let track = GatePolicyRegions(tool: gate, protection: .noAccess, denial: nil)
    let level: SecretGateProtection = switch expected {
    case .readOnly: .readOnly
    case .localWrite: .readOnlyAndLocalWrites
    case .mutating: .fullExceptSecretDumps
    case .secretDump: .fullIncludingSecretDumps
    case .unknown: .unknownOnly
    case .update: .readOnlyAndUpdates
    }
    let column = try #require((track.levels + [.unknownOnly]).firstIndex(of: level))
    for allowEnd in 0...track.levels.count {
        for denyStart in allowEnd...track.columnCount {
            let rule = LauncherRule(access: track.protection(at: allowEnd), denial: track.denial(at: denyStart),
                                    runtime: .hardened)
            let policy = GateConfiguration(defaultAccess: .noAccess, launchers: [launcher.requirement: rule])
            var saved = try JSONDecoder().decode(GateConfiguration.self, from: JSONEncoder().encode(policy))
            try saved.validate()
            let decision: GateDecision = column >= denyStart ? .deny : column < allowEnd ? .allow : .approvalRequired
            #expect(saved.decision(for: request) == decision, "\(tool) \(expected) at \(allowEnd), \(denyStart)")
            saved.launchers.removeValue(forKey: launcher.requirement)
            #expect(saved.decision(for: request) == .approvalRequired)
        }
    }
}
