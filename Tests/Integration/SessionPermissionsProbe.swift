// Disposable guest only. All signed CLI processes remain suspended.
import Foundation
@testable import IrnBruHelper
@testable import IrnBruAuthorization

extension RevocationProbe {
    static func sharedLoginProbe(_ tool: CredentialTool) async throws {
        guard let store = tool.oauthService?.store else { throw AuthorizationFailure("Missing session store") }
        try check(try store.names().isEmpty && VaultStore().names().isEmpty, "Use an empty disposable guest")
        let gate = ToolApprovals(tool: tool)
        try BlessingService.shared.start(authentication: gate)
        defer { BlessingService.shared.stop(); gate.cancelAll() }
        let profiles: [String]
        switch tool {
        case .az: profiles = ["AzureCloud"]
        case .firebase: profiles = ["default"]
        case .vercel: profiles = ["a", "b"].map { String(repeating: $0, count: 64) }
        case .cf: profiles = ["Work", "Personal"]
        default: throw AuthorizationFailure("Unsupported session fixture")
        }
        var keys = [String]()
        defer { for key in keys { try? store.delete(key) } }
        for profile in profiles {
            let key: String
            let value: String
            if tool == .cf {
                key = CloudflareContext(profile: profile, account: "", zone: "", operation: "auth login").key
                value = cloudflareToken(profile)
                try CloudflareContext.validateCredential(value)
            } else {
                key = try CloudSessionContext(profile: profile).key(for: tool)
                value = #"{"token":"fixture-\#(profile)"}"#
            }
            try store.write(Data(value.utf8), account: key)
            keys.append(key)
        }
        let executable = tool.rawValue
        let path = FileManager.default.currentDirectoryPath + "/\(executable.capitalized).app/Contents/MacOS/\(executable)"
        try await savedRules(path, key: keys[0], session: tool)
        try await sessionWindow(path, tool: tool, key: keys[0], store: store)
    }

    static func cloudflareToken(_ token: String) -> String {
        #"{"oauth_token":"\#(token)","expiration_time":"2035-01-01T00:00:00.000Z","scopes":["fixture"],"refresh_token":"fixture"}"#
    }

    static func sessionWindow(_ path: String, tool: CredentialTool, key: String, store: VaultStore) async throws {
        let gate = ToolApprovals(tool: tool)
        defer { gate.cancelAll() }
        var active = [ActiveGrant]()
        gate.grantsChanged = { active = $0 }
        guard let kind = ManagedTarget(rawValue: tool.rawValue) else { throw AuthorizationFailure("Missing managed target") }
        let scope = try tool.hasCredentialGates ? tool.credentialGate(key: key) : gate.gateID
        func policy(_ level: SecretGateProtection) async throws {
            let edit = GateEdit(revision: gate.policy(for: scope).revision, launcher: nil,
                                rule: LauncherRule(access: level, runtime: .hardened))
            try await gate.editGate(JSONEncoder().encode(edit), for: scope)
        }
        let replacement: String
        switch tool {
        case .gcloud:
            guard let data = try store.read(key) else { throw AuthorizationFailure("Missing Google fixture") }
            replacement = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "fixture", with: "replacement")
            try GcloudContext.validateCredential(replacement)
        case .cf:
            replacement = cloudflareToken("replacement")
            try CloudflareContext.validateCredential(replacement)
        case .doctl: replacement = #"{"access_token":"replacement"}"#
        case .fly: replacement = "replacement"
        default: replacement = #"{"token":"replacement"}"#
        }
        enum Review { case timed, once, deny, automatic }
        func exercise(_ args: [String], _ command: String, _ review: Review,
                      operation: CredentialOperation = .use, profile: String? = nil) async throws {
            let pid = try suspendedClient(path, arguments: args)
            defer { kill(pid, SIGKILL); waitpid(pid, nil, 0) }
            let verified = try await ExecutionEvidence.inspect(ProcessExecution.capture(pid), requiredTarget: path, kind: kind)
            let prepared = try await gate.prepareRequest(verified)
            let context = tool == .fly ? FlyContext(app: nil, command: "flyctl " + command) : nil
            let google = tool == .gcloud ? try googleContext(profile ?? "a@example.invalid") : nil
            let cloud = tool.usesCloudSession ? (profile ?? CloudSessionContext.profile(forKey: key)).map { CloudSessionContext(profile: $0) } : nil
            let cf = tool == .cf ? CloudflareContext(profile: profile ?? "Work", account: "", zone: args.first == "zones" ? String(repeating: "a", count: 32) : "",
                                                       operation: args.prefix(2).joined(separator: " ")) : nil
            let key = try cloud?.key(for: tool) ?? google.map { GcloudContext.key(for: $0.account) } ?? cf?.key ?? key
            let original = try store.read(key)
            var performed = 0
            var replies = [Result<String?, Error>]()
            try gate.submit(operation: operation, key: key, prepared: prepared,
                            proposed: operation == .save ? replacement : nil, cancellation: RequestCancellation(),
                            gcloudContext: google, cfContext: cf, flyContext: context, cloudContext: cloud,
                            performOAuth: {
                                performed += 1
                                switch operation {
                                case .use: return original.map { String(decoding: $0, as: UTF8.self) }
                                case .save: try store.write(Data(replacement.utf8), account: key)
                                case .delete: try store.delete(key)
                                }
                                return nil
                            }, validateContext: {
                                try check(try store.read(key) == original, "Stale session")
                            },
                            notify: {}, finish: { result, _ in replies.append(result) })
            if review != .automatic {
                if performed == 1, operation == .use, original == Data(replacement.utf8),
                   replies.count == 1, try replies[0].get() == replacement {
                    throw AuthorizationFailure("Old grant released the replacement credential")
                }
                guard let request = gate.pendingSummaries.first, replies.isEmpty, performed == 0 else {
                    throw AuthorizationFailure("Expected review for " + args.joined(separator: " "))
                }
                if review == .deny {
                    do { try await gate.decide(id: request.id, action: "deny", configuration: nil) }
                    catch let error as AuthorizationFailure where error.message.contains("You denied") {}
                    try check(performed == 0 && gate.pendingSummaries.isEmpty, "Denied session request executed")
                    return
                }
                try await gate.decide(id: request.id, action: review == .once ? "allowOnce" : "allowTimed", configuration: nil)
            }
            let expected = operation == .use ? original.map { String(decoding: $0, as: UTF8.self) } : nil
            try check(try performed == 1 && replies.count == 1 && replies[0].get() == expected,
                      "Missing session approval for " + args.joined(separator: " "))
        }
        func end() throws {
            guard active.count == 1, let id = active.first?.id else { throw AuthorizationFailure("Missing session grant") }
            try gate.controlTemporary(id, action: "end")
        }
        try await policy(.noAccess)
        if tool == .supabase {
            let first = "abcdefghijklmnopqrst"
            let second = "bcdefghijklmnopqrstu"
            let deploy = ["functions", "deploy", "hello", "--project-ref", first]
            let keys = ["projects", "api-keys", "--project-ref", first]
            try await exercise(deploy, "", .timed)
            try await exercise(["functions", "deploy", "hello", "--project-ref", second], "", .automatic)
            try await exercise(deploy, "", .deny, profile: "work")
            try await exercise(keys, "", .deny)
            try await exercise(["future"], "", .deny)
            try end()
            try await exercise(deploy, "", .deny)
            try await exercise(keys, "", .timed)
            try await exercise(keys, "", .automatic)
            try await exercise(["projects", "api-keys", "--project-ref", second], "", .deny)
            try end()
            try await policy(.fullIncludingSecretDumps)
            try await exercise(keys, "", .automatic)
            try await exercise(keys, "", .deny, profile: "work")
            try await exercise(["logout"], "", .deny, operation: .delete)
            print("Supabase profile, project, disclosure, revocation and denied changes passed")
        }
        if tool.hasCredentialGates {
            let write: [String], login: [String], logout: [String], other: String
            switch tool {
            case .cf:
                write = ["zones", "delete", "--zone", String(repeating: "a", count: 32)]
                login = ["auth", "login"]
                logout = ["auth", "logout"]
                other = "Personal"
            case .vercel:
                write = ["deploy"]
                login = ["login"]
                logout = ["logout"]
                other = String(repeating: "b", count: 64)
            case .gcloud:
                write = ["services", "enable", "fixture"]
                login = ["auth", "login"]
                logout = ["auth", "revoke"]
                other = "b@example.invalid"
            case .doctl:
                write = ["compute", "droplet", "delete", "123"]
                login = ["auth", "login", "--context", "work"]
                logout = ["auth", "remove", "--context", "work"]
                other = "personal"
            case .supabase:
                write = ["functions", "deploy", "hello", "--project-ref", "abcdefghijklmnopqrst"]
                login = ["login"]
                logout = ["logout"]
                other = "work"
            default: throw AuthorizationFailure("Missing profile fixture")
            }
            try await policy(.readOnly)
            try await exercise(write, "", .timed)
            try await exercise(write, "", .timed, profile: other)
            try check(active.count == 2, "Missing separate profile grants")
            let original = try store.read(key)
            try check(original != nil && original != Data(replacement.utf8), "Missing distinct original")
            try await exercise(login, "", .deny, operation: .save)
            try await exercise(logout, "", .deny, operation: .delete)
            try check(try store.read(key) == original && active.count == 2, "Denial changed login or grants")
            try await exercise(write, "", .automatic)
            try await exercise(write, "", .automatic, profile: other)
            print(tool.rawValue, "independent grants and denied changes passed")
            try await exercise(login, "", .once, operation: .save)
            try check(try store.read(key) == Data(replacement.utf8), "Token was not replaced")
            try await exercise(write, "", .deny)
            try check(active.count == 1, "Grant survived profile login replacement")
            try await exercise(write, "", .automatic, profile: other)
            try await exercise(write, "", .timed)
            try await exercise(logout, "", .once, operation: .delete)
            try check(try store.read(key) == nil && active.count == 1, "Unexpected logout scope")
            try await exercise(write, "", .automatic, profile: other)
            try end()
            try await exercise(write, "", .deny, profile: other)
            print(tool.rawValue, "profile-specific replacement and logout passed")
            return
        }
        if tool == .railway {
            func railway(_ args: [String], _ review: Review) async throws {
                try await exercise(args, "", review)
            }
            try await railway(["service", "status", "--project", "alpha", "--environment", "dev"], .timed)
            try await railway(["service", "status", "--project", "beta", "--environment", "dev"], .automatic)
            try await railway(["service", "status", "--project", "alpha", "--environment", "prod"], .automatic)
            try await railway(["variables", "list"], .deny)
            try await railway(["future"], .deny)
            try end()
            try await railway(["service", "status", "--project", "alpha", "--environment", "dev"], .deny)
            try await railway(["run", "--environment", "dev", "env"], .timed)
            try await railway(["run", "--environment", "dev", "env"], .automatic)
            try await railway(["run", "--environment", "prod", "env"], .deny)
            try await railway(["run", "--environment", "dev", "pwd"], .deny)
            try end()
            try await policy(.fullIncludingSecretDumps)
            try await railway(["service", "restart"], .automatic)
            print("Railway project, environment, disclosure and explicit revocation passed")
        } else if tool == .fly {
            try await exercise(["deploy", "-a", "alpha"], "deploy", .timed)
            try await exercise(["deploy", "-a", "beta"], "deploy", .automatic)
            try await exercise(["auth", "token"], "auth token", .deny)
            try await exercise(["logs", "-a", "alpha"], "logs", .deny)
            try end()
            try await exercise(["deploy", "-a", "alpha"], "deploy", .deny)
            try await exercise(["tokens", "create", "deploy", "-a", "alpha"], "tokens create deploy", .timed)
            try await exercise(["tokens", "create", "deploy", "-a", "alpha"], "tokens create deploy", .automatic)
            try await exercise(["tokens", "create", "deploy", "-a", "beta"], "tokens create deploy", .deny)
            try end()
            try await policy(.fullIncludingSecretDumps)
            try await exercise(["deploy", "-a", "beta"], "deploy", .automatic)
        }
        let login = tool == .fly ? ["auth", "login"] : ["login"]
        let logout = tool == .fly ? ["auth", "logout"] : ["logout"]
        let write: [String]
        switch tool {
        case .railway: write = ["service", "restart"]
        case .fly: write = ["deploy", "-a", "alpha"]
        case .az: write = ["account", "set", "--subscription", "fixture"]
        case .firebase: write = ["deploy", "--only", "hosting"]
        default: throw AuthorizationFailure("Missing shared session fixture")
        }
        try await exercise(login, "auth login", .deny, operation: .save)
        try await exercise(logout, "auth logout", .deny, operation: .delete)
        try await policy(.readOnly)
        try await exercise(write, "deploy", .deny)
        try await exercise(write, "deploy", .timed)
        let original = try store.read(key)
        try check(original != nil && original != Data(replacement.utf8), "Missing distinct original")
        try await exercise(login, "auth login", .deny, operation: .save)
        try await exercise(logout, "auth logout", .deny, operation: .delete)
        try check(try store.read(key) == original && active.count == 1, "Denial changed login or grant")
        try await exercise(write, "deploy", .automatic)
        print(tool.rawValue, "grant reuse and denied changes passed")
        try await exercise(login, "auth login", .once, operation: .save)
        try check(try store.read(key) == Data(replacement.utf8), "Login was not replaced")
        try await exercise(write, "deploy", .deny)
        try check(active.isEmpty, "Grant survived login replacement")
        try await exercise(write, "deploy", .timed)
        try await exercise(logout, "auth logout", .once, operation: .delete)
        try check(try store.read(key) == nil && active.isEmpty, "Logout retained access")
        print(tool.rawValue, "mutation denial, replacement and logout passed")
    }
}
