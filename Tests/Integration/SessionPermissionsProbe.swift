// Disposable guest only. All signed CLI processes remain suspended.
import Foundation
@testable import IrnBruHelper
@testable import IrnBruAuthorization

extension RevocationProbe {
    static func sessionWindow(_ path: String, tool: CredentialTool, key: String, store: VaultStore) async throws {
        let gate = ToolApprovals(tool: tool)
        defer { gate.cancelAll() }
        var active = [ActiveGrant]()
        gate.grantsChanged = { active = $0 }
        func policy(_ level: SecretGateProtection) async throws {
            let edit = GateEdit(revision: gate.policy(for: gate.gateID).revision, launcher: nil,
                                rule: LauncherRule(access: level, runtime: .hardened))
            try await gate.editGate(JSONEncoder().encode(edit), for: gate.gateID)
        }
        let replacement = tool == .railway ? #"{"token":"replacement"}"# : "replacement"
        enum Review { case timed, once, deny, automatic }
        func exercise(_ args: [String], _ command: String, _ review: Review,
                      operation: CredentialOperation = .use) async throws {
            let pid = try suspendedClient(path, arguments: args)
            defer { kill(pid, SIGKILL); waitpid(pid, nil, 0) }
            let verified = try await ExecutionEvidence.inspect(ProcessExecution.capture(pid), requiredTarget: path, kind: tool == .railway ? .railway : .fly)
            let prepared = try await gate.prepareRequest(verified)
            let context = tool == .fly ? FlyContext(app: nil, command: "flyctl " + command) : nil
            let original = try store.read(key)
            var performed = 0
            var replies = [Result<String?, Error>]()
            try gate.submit(operation: operation, key: key, prepared: prepared,
                            proposed: operation == .save ? replacement : nil, cancellation: RequestCancellation(),
                            flyContext: context, cloudContext: tool == .railway ? CloudSessionContext(profile: "default") : nil,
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
        } else {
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
        let login = tool == .railway ? ["login"] : ["auth", "login"]
        let logout = tool == .railway ? ["logout"] : ["auth", "logout"]
        let write = tool == .railway ? ["service", "restart"] : ["deploy", "-a", "alpha"]
        try await exercise(login, "auth login", .deny, operation: .save)
        try await exercise(logout, "auth logout", .deny, operation: .delete)
        try await policy(.readOnly)
        try await exercise(write, "deploy", .deny)
        try await exercise(write, "deploy", .timed)
        try await exercise(login, "auth login", .deny, operation: .save)
        try await exercise(logout, "auth logout", .deny, operation: .delete)
        try await exercise(write, "deploy", .automatic)
        try await exercise(login, "auth login", .once, operation: .save)
        try check(try store.read(key) == Data(replacement.utf8), "Login was not replaced")
        try check(active.isEmpty, "Grant survived login replacement")
        try await exercise(write, "deploy", .deny)
        try await exercise(write, "deploy", .timed)
        try await exercise(logout, "auth logout", .once, operation: .delete)
        try check(try store.read(key) == nil && active.isEmpty, "Logout retained access")
        print(tool.rawValue, "mutation denial, replacement and logout passed")
    }
}
