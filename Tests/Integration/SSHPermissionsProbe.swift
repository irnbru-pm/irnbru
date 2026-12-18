// Run only in an empty disposable guest with the loopback fixture described in the audit.
import Foundation
@testable import IrnBruAuthorization
@testable import IrnBruHelper

extension RevocationProbe {
    static func sshPermissions() async throws {
        let config = VaultStore(service: sshAgentConfigurationService)
        let credentials = VaultStore()
        let dir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let authorized = dir.appendingPathComponent("authorized")
        try check(try config.read("configuration") == nil && credentials.names().isEmpty &&
                  !FileManager.default.fileExists(atPath: authorized.path), "Requires an empty SSH fixture")
        var keys = [SSHAgentCredential]()
        defer {
            try? FileManager.default.removeItem(at: authorized)
            try? config.delete("configuration")
            for key in keys { try? credentials.delete(key.secretName) }
        }
        for name in ["First", "Second"] {
            let value = String(decoding: try await SSHKeyTool.run("generate"), as: UTF8.self)
            let publicKey = String(decoding: try await SSHKeyTool.run("public", credential: value), as: UTF8.self)
            let key = SSHAgentCredential(name: name, publicKey: publicKey)
            keys.append(key)
            try credentials.write(JSONEncoder().encode(CredentialValue(value: value)), account: key.secretName)
        }
        func select(_ key: SSHAgentCredential) throws {
            try (key.publicKey + "\n").write(to: authorized, atomically: true, encoding: .utf8)
        }
        try select(keys[0])
        try config.write(JSONEncoder().encode(SSHAgentConfiguration(enabled: true, credentials: keys)), account: "configuration")
        let auth = ToolApprovals()
        try BlessingService.shared.start(authentication: auth)
        defer { BlessingService.shared.stop(); auth.cancelAll() }
        let agent = SSHService(authentication: auth)
        defer { agent.stop() }
        try check(agent.isRunning, "Agent startup failed")
        let first = try agent.gate(keys[0].gateID)
        let second = try agent.gate(keys[1].gateID)
        func edit(_ access: SecretGateProtection, denial: SecretGateProtection? = nil) async throws {
            let change = GateEdit(revision: first.currentRevision, launcher: nil,
                rule: LauncherRule(access: access, denial: denial, runtime: .hardened))
            try await first.editGate(JSONEncoder().encode(change), for: keys[0].gateID)
        }
        var active = [ActiveGrant]()
        first.grantsChanged = { active = $0 }
        let remote = "ssh://admin@127.0.0.1:32222" + dir.path
        let read = ["ls-remote", remote + "/alpha.git"]
        let fetch = ["fetch", "--no-tags", remote + "/alpha.git", "refs/heads/probe"]
        let archive = ["archive", "--remote=" + remote + "/alpha.git", "refs/heads/probe"]
        let other = ["ls-remote", remote + "/beta.git"]
        let override = ["-c", "core.sshCommand=/usr/bin/ssh -F /dev/null -oBatchMode=yes -oIdentityFile=none -oStrictHostKeyChecking=yes -oIdentityAgent=" + agent.socketPath] + read
        let push = ["push", remote + "/alpha.git", "HEAD:refs/heads/probe"]
        let shell = ["-F", "/dev/null", "-oBatchMode=yes", "-oIdentityFile=none", "-oStrictHostKeyChecking=yes",
                     "-oIdentityAgent=" + agent.socketPath, "-p", "32222", "admin@127.0.0.1", "true"]
        func perform(_ args: [String], gate: ToolApprovals, decision: String? = nil, success: Bool = true) async throws {
            let previous = gate.historyEvents.first?.id
            let ordinary = args == shell || args.first == "-F"
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: ordinary ? "/usr/bin/ssh" : "/usr/bin/git")
            proc.arguments = args
            proc.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin", "GIT_TERMINAL_PROMPT": "0"]
            proc.currentDirectoryURL = dir.appendingPathComponent("client")
            proc.standardInput = FileHandle.nullDevice
            proc.standardOutput = FileHandle.nullDevice
            try proc.run()
            defer { if proc.isRunning { proc.terminate() } }
            var prompted = false
            for _ in 0..<200 where proc.isRunning {
                if let request = gate.pendingSummaries.first {
                    guard let decision, !prompted else { throw AuthorizationFailure("Unexpected prompt: " + request.details) }
                    if args == override {
                        try check(!request.remembersApproval, "Unverified Git transport offered a grant")
                    }
                    prompted = true
                    print("prompt", request.title, request.classification, decision)
                    do { try await gate.decide(id: request.id, action: decision, configuration: nil) }
                    catch let e as AuthorizationFailure where decision == "deny" && e.message.contains("You denied") {}
                }
                try await Task.sleep(for: .milliseconds(50))
            }
            try check(!proc.isRunning && (proc.terminationStatus == 0) == success && prompted == (decision != nil),
                      "Unexpected result for " + args[0])
            guard let event = gate.historyEvents.first, event.id != previous,
                  event.outcome == (success ? .allowed : .denied) else {
                throw AuthorizationFailure("Missing SSH authorization history for " + args[0])
            }
            print(args[0], event.outcome.rawValue, prompted ? "reviewed" : "automatic")
            // Let the loopback test server clear its failed-authentication penalty.
            if !success { try await Task.sleep(for: .seconds(7)) }
        }
        try await perform(read, gate: first, decision: "allowOnce")
        try await edit(.readOnly)
        try await perform(read, gate: first)
        try await edit(.readOnly, denial: .fullExceptSecretDumps)
        try await perform(push, gate: first, success: false)
        try await edit(.readOnly)
        try await perform(shell, gate: first, decision: "allowOnce")
        try await edit(.fullExceptSecretDumps)
        try await perform(push, gate: first)
        try await perform(read, gate: first)
        try await perform(shell, gate: first, decision: "allowOnce")
        try await edit(.fullIncludingSecretDumps)
        try await perform(shell, gate: first)
        try await perform(override, gate: first, decision: "allowOnce")
        try select(keys[1])
        try await perform(read, gate: second, decision: "allowOnce")
        try select(keys[0])
        print("Standing rules and second key passed")
        try await edit(.noAccess)
        try await perform(read, gate: first, decision: "allowTimed")
        try await perform(read, gate: first)
        try await perform(fetch, gate: first)
        // Fetch and archive are separate read services until a push covers both.
        try await perform(archive, gate: first, decision: "allowTimed")
        try await perform(archive, gate: first)
        try check(active.count == 2, "Expected two service-specific read windows")
        try await perform(other, gate: first, decision: "allowOnce")
        try await perform(push, gate: first, decision: "deny", success: false)
        try await perform(shell, gate: first, decision: "allowOnce")
        try await perform(push, gate: first, decision: "allowTimed")
        try await perform(read, gate: first)
        try await perform(push, gate: first)
        try await perform(archive, gate: first)
        try check(active.count == 1, "Expected push to replace both read windows")
        try first.controlTemporary(active[0].id, action: "end")
        try check(active.isEmpty, "Ended push window still active")
        try await perform(read, gate: first, decision: "allowOnce")
        try await perform(archive, gate: first, decision: "allowOnce")
        try await perform(push, gate: first, decision: "allowOnce")
        try await perform(shell, gate: first, decision: "allowTimed")
        try await perform(Array(shell.dropLast()) + ["echo fixture"], gate: first)
        try await perform(read, gate: first, decision: "allowOnce")
        try await edit(.noAccess)
        try check(active.isEmpty, "Policy edit left SSH grant active")
        try await perform(shell, gate: first, decision: "allowOnce")
        try await edit(.noAccess, denial: .noAccess)
        try await perform(read, gate: first, success: false)
        print("Timed grants and revocation passed")
    }
}
