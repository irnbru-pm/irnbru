// Signed test helper for a disposable Tart guest. No provider traffic or real credentials.
import AppKit
import IrnBruInstallation
@testable import IrnBruHelper
@testable import IrnBruAuthorization

extension RevocationProbe {
    static func isotopeUpdate(_ mode: String) async throws {
        try requireGuest()
        let tool = SignedCLIPackage.doctl
        let pin = tool.catalog
        func read(_ path: String) throws -> Data { try Data(contentsOf: URL(fileURLWithPath: path)) }
        let release = try JSONDecoder().decode(IsotopeRelease.self, from: read("doctl.json")).candidate(for: .doctl)
        if mode == "seed" {
            try check(!FileManager.default.fileExists(atPath: "/opt/bru"), "Use an empty guest")
            let store = try InstallationStore(catalog: .current)
            _ = try store.publishBundle(tool, archive: read("pin.tgz"), replacing: nil)
            return
        }
        if mode == "reject" || mode == "rollback" {
            let store = try InstallationStore(catalog: .current)
            let rollback = mode == "rollback"
            let active = rollback ? release : pin
            let candidate = rollback ? pin : release
            let payload = try read(rollback ? "pin.tgz" : "doctl.tgz")
            let path = try tool.executable
            func reject(_ data: Data, _ review: Catalog, replacing: String) throws {
                do {
                    _ = try store.publishBundle(tool, archive: data, replacing: replacing, reviewed: review)
                } catch {
                    print("Rejected", error.localizedDescription)
                    try check(try tool.executable == path && store.bundleState(tool).installed == active, "Active generation changed")
                    return
                }
                throw AuthorizationFailure("Unexpected activation")
            }
            try reject(payload.dropLast(), candidate, replacing: active.digest)
            try reject(payload, candidate, replacing: String(repeating: "0", count: 64))
            if rollback { try reject(payload, pin, replacing: active.digest) }
            else {
                var manifest = try JSONSerialization.jsonObject(with: read("doctl.json")) as! [String: Any]
                manifest["cdhash"] = String(repeating: "0", count: 40)
                let wrong = try JSONDecoder().decode(IsotopeRelease.self, from: JSONSerialization.data(withJSONObject: manifest))
                try reject(payload, wrong.candidate(for: .doctl), replacing: active.digest)
            }
            return
        }
        if mode == "upgrade" {
            let client = InstallationClient()
            let state = try await client.state(tool: "doctl")
            try check(state.installed == pin && state.candidate == release && state.updateAvailable, "Missing live update")
            let old = try tool.executable
            let result = try await ToolUpdates(installer: client).update(candidate: release.digest, replacing: pin.digest, tool: "doctl", foreground: false)
            print(result)
            try check(try !tool.isActive(executable: old, codeHash: tool.codeHash), "Old generation still accepted")
            return
        }
        let expected = mode == "before" ? pin : release
        let state = try await InstallationClient().state(tool: "doctl")
        try check(state.installed == expected, "Unexpected installed receipt")
        let store = VaultStore(service: "dev.mxcl.irnbru.doctl-sessions")
        try check(try store.names().isEmpty && VaultStore().names().isEmpty, "Use an empty guest")
        let gate = ToolApprovals(tool: .doctl)
        try BlessingService.shared.start(authentication: gate)
        let service = OAuthService(gate, package: .doctl)
        defer { service.stop(); BlessingService.shared.stop(); gate.cancelAll() }
        let key = try CloudSessionContext(profile: "work").key(for: .doctl)
        let scope = CredentialTool.doctl.gateID(profile: "work")
        try store.write(Data(#"{"access_token":"synthetic"}"#.utf8), account: key)
        defer { try? store.delete(key) }
        if mode == "before" {
            let edit = GateEdit(revision: gate.policy(for: scope).revision, launcher: nil,
                                rule: LauncherRule(access: .noAccess, runtime: .hardened))
            try await gate.editGate(JSONEncoder().encode(edit), for: scope)
            try gate.policy(for: scope).revision.uuidString.write(toFile: "revision", atomically: true, encoding: .utf8)
        }
        let policy = gate.policy(for: scope)
        try check(try policy.revision.uuidString == String(contentsOfFile: "revision", encoding: .utf8) && policy.defaultRule.access == .noAccess, "Saved rule changed")
        try service.start()
        let client = Process()
        client.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        client.arguments = ["-p", "(version 1)(allow default)(deny network-outbound)", "/opt/bru/bin/doctl", "account", "get", "--context", "work"]
        try client.run()
        defer { if client.isRunning { client.terminate() } }
        var prompts = 0
        for _ in 0..<400 {
            if !client.isRunning { break }
            try await Task.sleep(for: .milliseconds(50))
            if let request = gate.pendingSummaries.first {
                prompts += 1
                gate.cancelAll()
                print("Canceled synthetic review", request.id)
            }
        }
        try check(!client.isRunning && client.terminationStatus != 0 && prompts == 1, "Expected one blocked credential review")
        print("Verified", expected.version, policy.revision)
    }
}
