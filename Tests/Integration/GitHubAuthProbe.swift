import AppKit
@testable import IrnBruHelper
@testable import IrnBruAuthorization

extension RevocationProbe {
    // Suspended signed clients. Replay the keyring calls without contacting GitHub.
    static func githubAuth() async throws {
        let store = VaultStore()
        try check(try store.names().isEmpty, "Use an empty disposable guest")
        let config = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        setenv("GH_CONFIG_DIR", config.path, 1)
        defer { try? FileManager.default.removeItem(at: config) }
        let gate = ToolApprovals()
        try BlessingService.shared.start(authentication: gate)
        defer { gate.cancelAll(); BlessingService.shared.stop() }
        var grants = [ActiveGrant]()
        gate.grantsChanged = { grants = $0 }
        let a = GitHubAuthFlow.Account(host: "github.com", user: "fixture")
        let b = GitHubAuthFlow.Account(host: "github.com", user: "other")
        func seed(_ key: String, _ value: String) throws {
            try store.write(JSONEncoder().encode(CredentialValue(value: value)), account: key)
        }
        let service = GitHubService(approvals: gate)
        try service.start()
        defer { service.stop() }
        let path = URL(fileURLWithPath: "/opt/bru/bin/gh").resolvingSymlinksInPath().path
        for test in ["internal", "login", "refresh", "switch", "logout", "revoke", "external", "substitute", "deny", "second", "renewable", "disabled"] {
            print(path, test)
            defer { for key in [a.token, a.alias, a.renewable, b.token] { try? store.delete(key) } }
            let command = ["login", "switch", "logout"].contains(test) ? test : "refresh"
            let users = test == "switch" ? "    other:\n" : ""
            let hosts = test == "login" ? "" : "github.com:\n  users:\n    fixture:\n" + users + "  user: fixture\n"
            try Data(hosts.utf8).write(to: config.appendingPathComponent("hosts.yml"))
            if test != "login" {
                try seed(a.token, "old")
                try seed(a.alias, "old")
            }
            if test == "switch" { try seed(b.token, "other") }
            let args = test == "internal" ? ["pr", "list"] : ["auth", command]
            let pid = try suspendedClient(path, arguments: args)
            defer { kill(pid, SIGKILL); waitpid(pid, nil, 0) }
            func step(_ operation: CredentialOperation, _ key: String, _ value: String? = nil,
                      prompt: Bool = false, reject: Bool = false, client: pid_t? = nil) async throws {
                let id = try ProcessExecution.capture(client ?? pid)
                let verified = try await ExecutionEvidence.inspect(id, requiredTarget: id.path, kind: .github)
                let prepared = try await gate.prepareRequest(verified)
                var reply: Result<String?, Error>?
                try gate.submit(operation: operation, key: key, prepared: prepared, proposed: value,
                    cancellation: RequestCancellation(), notify: {}, finish: { result, _ in reply = result })
                let item = gate.pendingSummaries.first
                try check(prompt == (item != nil), "Unexpected prompt count for \(operation) \(key)")
                if let item {
                    if test == "disabled" { try check(item.primaryAllowAction == "allowOnce", "Reuse enabled") }
                    if !reject && test != "internal" { try check(item.primaryAllowAction == "allowAuthentication", "No auth option: \(item)") }
                    if reject { try? await gate.decide(id: item.id, action: "deny", configuration: nil) }
                    else { try await gate.decide(id: item.id, action: item.primaryAllowAction, configuration: nil) }
                }
                guard let reply else { throw AuthorizationFailure("Missing result") }
                if reject {
                    if case .success = reply { throw AuthorizationFailure("Accepted after denial") }
                } else { _ = try reply.get() }
            }
            if test == "internal" {
                let old = #"{"access_token":"old","refresh_token":"original"}"#
                let new = #"{"access_token":"new","refresh_token":"rotated"}"#
                try seed(a.renewable, old)
                let scope = try CredentialTool.gh.credentialGate(key: a.renewable)
                let edit = GateEdit(revision: gate.policy(for: scope).revision, launcher: nil,
                                    rule: LauncherRule(access: .readOnly, runtime: .hardened))
                try await gate.editGate(JSONEncoder().encode(edit), for: scope)
                try await step(.use, a.renewable)
                try await step(.save, a.renewable, new)
                try await step(.use, a.renewable)
                try await step(.save, a.renewable, "not a pair", prompt: true, reject: true)
                continue
            }
            if test == "refresh" {
                let scope = try CredentialTool.gh.credentialGate(key: a.token)
                let edit = GateEdit(revision: gate.policy(for: scope).revision, launcher: nil,
                                    rule: LauncherRule(access: .fullExceptSecretDumps, runtime: .hardened))
                try await gate.editGate(JSONEncoder().encode(edit), for: scope)
            }
            if test == "disabled" {
                gate.setApprovalPreferences(KeychainDefaults(rememberApprovals: false))
                defer { gate.setApprovalPreferences(KeychainDefaults()) }
                try await step(.use, a.token, prompt: true, reject: true)
                try check(grants.isEmpty, "Disabled reuse granted a window")
                continue
            }
            if test != "login" { try await step(.use, a.token, prompt: true, reject: test == "deny") }
            switch test {
            case "renewable":
                try await step(.save, a.renewable, "synthetic pair")
                try await step(.delete, a.token)
                try await step(.delete, a.alias)
                try await step(.use, a.renewable)
            case "deny": break
            case "second":
                let other = try suspendedClient(path, arguments: args)
                defer { kill(other, SIGKILL); waitpid(other, nil, 0) }
                try await step(.use, a.token, prompt: true, reject: true, client: other)
                guard let grant = grants.first else { throw AuthorizationFailure("Missing first grant") }
                try gate.controlTemporary(grant.id, action: "end")
            case "external", "revoke":
                guard let grant = grants.first else { throw AuthorizationFailure("Missing grant") }
                if test == "external" { try seed(a.alias, "changed") }
                else { try gate.controlTemporary(grant.id, action: "end") }
                try await step(.use, a.token, prompt: true, reject: true)
            case "logout":
                try await step(.delete, a.renewable)
                try await step(.delete, a.token)
                try await step(.delete, a.alias)
            case "switch":
                try await step(.delete, a.alias)
                try await step(.use, b.token)
                try await step(.save, a.alias, "other")
            default:
                if test != "login" { try await step(.use, a.token) }
                try await step(.save, a.token, "new", prompt: test == "login")
                try await step(.delete, a.renewable)
                try await step(.delete, a.alias)
                try await step(.use, a.token)
                if test == "substitute" { try await step(.save, a.alias, "wrong", prompt: true, reject: true) }
                else { try await step(.save, a.alias, "new") }
            }
            try check(grants.isEmpty, "Grant survived \(test)")
        }
        defer { for key in [a.token, a.alias, b.token] { try? store.delete(key) } }
        try seed(a.token, "old")
        try seed(a.alias, "old")
        try seed(b.token, "other")
        try Data("github.com:\n  users:\n    fixture:\n    other:\n  user: fixture\n".utf8)
            .write(to: config.appendingPathComponent("hosts.yml"))
        for (command, user) in [("switch", "other"), ("logout", "other"), ("logout", "fixture")] {
            print("XPC", command, user)
            let client = Process()
            client.executableURL = URL(fileURLWithPath: path)
            client.arguments = ["auth", command, "--hostname", a.host, "--user", user]
            client.environment = ["HOME": NSHomeDirectory(), "GH_CONFIG_DIR": config.path,
                                  "GH_NO_UPDATE_NOTIFIER": "1", "GH_PROMPT_DISABLED": "1"]
            try client.run()
            defer { if client.isRunning { client.terminate() } }
            var prompts = 0
            for _ in 0..<300 where client.isRunning {
                if let item = gate.pendingSummaries.first {
                    prompts += 1
                    try check(prompts == 1 && item.primaryAllowAction == "allowAuthentication",
                              "Extra or unexpected XPC prompt: \(item.title) \(item.credential)")
                    try await gate.decide(id: item.id, action: item.primaryAllowAction, configuration: nil)
                }
                try await Task.sleep(for: .milliseconds(50))
            }
            try check(!client.isRunning && client.terminationStatus == 0 && prompts == 1, "CLI failed")
            try check(grants.isEmpty, "Unfinished XPC grant")
        }
        try check(try store.names().isEmpty, "Logout left records")
    }
}
