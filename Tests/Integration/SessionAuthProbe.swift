import AppKit
import CryptoKit
import IrnBruInstallation
@testable import IrnBruHelper
@testable import IrnBruAuthorization

extension RevocationProbe {
    // Replay credential exchanges using suspended, signed clients. Never contact a provider.
    static func sessionAuthentication(_ tool: CredentialTool) async throws {
        guard let store = tool.oauthService?.store, let package = SignedCLIPackage(rawValue: tool.rawValue),
              let kind = ManagedTarget(rawValue: tool.rawValue) else { throw AuthorizationFailure("Unknown fixture") }
        try check(try store.names().isEmpty, "Use a disposable guest with empty stores")
        let path = try package.executable
        let gate = ToolApprovals(tool: tool)
        try BlessingService.shared.start(authentication: gate)
        defer { gate.cancelAll(); BlessingService.shared.stop() }
        var grants = [ActiveGrant]()
        gate.grantsChanged = { grants = $0 }
        var login = ["login"], logout = ["logout"], profile = "default"
        switch tool {
        case .doctl:
            profile = "work"
            login = ["auth", "login", "--context", profile]
            logout = ["auth", "remove", "--context", profile]
        case .cf:
            profile = "Work"
            login = ["auth", "login", "--profile", profile]
            logout = ["auth", "logout", "--profile", profile]
        case .gcloud:
            profile = "a@example.invalid"
            login = ["auth", "login"]
            logout = ["auth", "revoke", profile]
        case .supabase: profile = "supabase"
        case .vercel: profile = "cli-" + String(repeating: "a", count: 16)
        default: break
        }
        let google = tool == .gcloud ? try googleContext(profile) : nil
        let cloud = tool.usesCloudSession ? CloudSessionContext(profile: profile) : nil
        for test in ["fresh", "replace", "remove", "deny", "external", "end", "opposite", "disabled"] {
            print(tool.rawValue, test)
            let args = test == "remove" ? logout : login
            let cf = tool == .cf ? CloudflareContext(profile: profile, account: "", zone: "", operation: args.prefix(2).joined(separator: " ")) : nil
            let key = try cloud?.key(for: tool) ?? google.map { GcloudContext.key(for: $0.account) } ?? cf!.key
            let old = Data(#"{"token":"fixture"}"#.utf8)
            let new = Data(#"{"token":"replacement"}"#.utf8)
            if test != "fresh" { try store.write(old, account: key) }
            defer { try? store.delete(key) }
            gate.setApprovalPreferences(KeychainDefaults(rememberApprovals: test != "disabled"))
            let pid = try suspendedClient(path, arguments: args)
            defer { kill(pid, SIGKILL); waitpid(pid, nil, 0) }
            func step(_ op: CredentialOperation, prompt: Bool = false, reject: Bool = false) async throws {
                let id = try ProcessExecution.capture(pid)
                let verified = try await ExecutionEvidence.inspect(id, requiredTarget: path, kind: kind)
                let prepared = try await gate.prepareRequest(verified)
                let original = try store.read(key)
                var reply: Result<String?, Error>?
                try gate.submit(operation: op, key: key, prepared: prepared,
                    proposed: op == .save ? String(decoding: new, as: UTF8.self) : nil,
                    cancellation: RequestCancellation(), gcloudContext: google, cfContext: cf,
                    cloudContext: cloud, sessionRecord: original, performOAuth: {
                        switch op {
                        case .use: return original.map { String(decoding: $0, as: UTF8.self) }
                        case .save: try store.write(new, account: key)
                        case .delete: try store.delete(key)
                        }
                        return nil
                    }, validateContext: { try check(try store.read(key) == original, "Changed during review") },
                    notify: {}, finish: { result, _ in reply = result })
                let item = gate.pendingSummaries.first
                try check(prompt == (item != nil), "Unexpected review for \(op)")
                if let item {
                    let auth = op == .use && test != "disabled"
                    try check((item.primaryAllowAction == "allowAuthentication") == auth, "Unexpected approval action")
                    if reject { try? await gate.decide(id: item.id, action: "deny", configuration: nil) }
                    else { try await gate.decide(id: item.id, action: item.primaryAllowAction, configuration: nil) }
                }
                guard let reply else { throw AuthorizationFailure("Missing reply") }
                if reject {
                    if case .success = reply { throw AuthorizationFailure("Accepted a denial") }
                } else { _ = try reply.get() }
            }
            try await step(.use, prompt: true, reject: test == "deny")
            if test == "deny" {
                try check(grants.isEmpty, "Denied operation granted access")
                continue
            }
            if test == "end" {
                guard let grant = grants.first else { throw AuthorizationFailure("Missing grant") }
                try gate.controlTemporary(grant.id, action: "end")
            }
            if test == "external" { try store.write(Data("changed".utf8), account: key) }
            let before = try store.read(key)
            let blocked = ["external", "end", "opposite", "disabled"].contains(test)
            if !blocked { try await step(.use) }
            let op: CredentialOperation = ["remove", "opposite"].contains(test) ? .delete : .save
            try await step(op, prompt: blocked, reject: blocked)
            if tool == .railway && !blocked { try await step(.use) }
            try check(try store.read(key) == (blocked ? before : op == .save ? new : nil), "Wrong final record")
            try check(grants.isEmpty, "Grant survived completion")
        }
    }
}

extension RevocationProbe {
    // Real launcher and worker, with outbound network blocked. Exercise
    // Google denial and Cloudflare's failure before local deletion.
    static func sessionAuthXPC(_ tool: CredentialTool) async throws {
        guard let store = tool.oauthService?.store, let package = SignedCLIPackage(rawValue: tool.rawValue)
        else { throw AuthorizationFailure("Missing fixture") }
        try check(try store.names().isEmpty, "Use an empty disposable guest")
        let gate = ToolApprovals(tool: tool)
        let service = OAuthService(gate, package: package)
        try BlessingService.shared.start(authentication: gate)
        defer { service.stop(); BlessingService.shared.stop() }
        try service.start()
        let approve = tool != .gcloud
        var profile = tool == .supabase ? "supabase" : "default"
        if tool == .vercel {
            let path = NSHomeDirectory() + "/Library/Application Support/com.vercel.cli/auth.json"
            profile = "cli-" + SHA256.hash(data: Data(path.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        }
        let key = try tool == .cf ? CloudflareContext(profile: profile, account: "", zone: "", operation: "auth logout").key
            : approve ? CloudSessionContext(profile: profile).key(for: tool) : nil
        let fixture = tool == .cf
            ? #"{"oauth_token":"fixture","expiration_time":"2035-01-01T00:00:00.000Z","scopes":["fixture"]}"#
            : #"{"token":"synthetic","access_token":"synthetic"}"#
        if let key { try store.write(Data(fixture.utf8), account: key) }
        defer { if let key { try? store.delete(key) } }
        var args = ["logout"]
        if tool == .doctl { args = ["auth", "remove", "--context", "default"] }
        if tool == .gcloud { args = ["auth", "revoke", "a@example.invalid"] }
        if tool == .cf { args = ["auth", "logout"] }
        let client = Process()
        client.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        client.arguments = ["-p", "(version 1)(allow default)(deny network-outbound)", "/opt/bru/bin/" + tool.rawValue] + args
        client.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin", "SUPABASE_YES": "true",
                              "CLOUDSDK_CORE_DISABLE_PROMPTS": "1", "DO_NOT_TRACK": "1"]
        let input = Pipe()
        if tool == .supabase { input.fileHandleForWriting.write(Data("y\n".utf8)) }
        input.fileHandleForWriting.closeFile()
        client.standardInput = input
        client.standardOutput = FileHandle.nullDevice
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { if tool == .gcloud { try? FileManager.default.removeItem(at: dir) } }
        if tool == .gcloud {
            client.environment?["CLOUDSDK_CONFIG"] = dir.path
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let index = dir.appendingPathComponent("irnbru_accounts.json")
            try Data(#"["a@example.invalid"]"#.utf8).write(to: index, options: .withoutOverwriting)
        }
        try client.run()
        defer { if client.isRunning { client.terminate() } }
        var prompts = 0
        for _ in 0..<500 where client.isRunning {
            if let item = gate.pendingSummaries.first {
                prompts += 1
                print(tool.rawValue, item.title, item.credential)
                try check(prompts == 1 && item.primaryAllowAction == "allowAuthentication", "Unexpected XPC prompt")
                if approve { try await gate.decide(id: item.id, action: item.primaryAllowAction, configuration: nil) }
                else { try? await gate.decide(id: item.id, action: "deny", configuration: nil) }
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        try check(!client.isRunning && prompts == 1, "Expected one XPC review")
        if tool == .cf, let key {
            try check(client.terminationStatus != 0, "Expected provider failure offline")
            try check(try store.read(key) == Data(fixture.utf8), "Failed revocation changed the login")
            print("Cloudflare offline failure preserved the record")
            return
        }
        try check((client.terminationStatus == 0) == approve, "Unexpected CLI result")
        try check(try store.names().isEmpty, "Unexpected final store")
    }
}
