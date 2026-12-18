// Disposable guest only. Export only synthetic payloads, public keys and signatures.
import Foundation
@testable import IrnBruAuthorization
@testable import IrnBruHelper

extension RevocationProbe {
    static func gpgPermissions() async throws {
        let dir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let app = dir.appendingPathComponent("IrnBru.app")
        let client = app.appendingPathComponent("Contents/MacOS/bru-gpg")
        let config = VaultStore(service: "dev.mxcl.irnbru.gpg-configuration")
        try check(try config.read("configuration") == nil && VaultStore().names().isEmpty &&
                  LauncherSettings.load().launchers.isEmpty, "Requires clean guest")
        let auth = ToolApprovals()
        try BlessingService.shared.start(authentication: auth)
        defer { BlessingService.shared.stop(); auth.cancelAll() }
        let service = GPGService(authentication: auth, appURL: app)
        try service.start()
        defer { service.stop() }
        let gate = service.approvals
        func snapshot(_ slot: Int) async throws -> GPGSnapshot {
            try await JSONDecoder().decode(GPGSnapshot.self, from: service.snapshot(slot: slot))
        }
        func change(_ action: String, _ slot: Int) async throws {
            let generation = try await snapshot(slot).configuration.generation
            let edit = GPGEdit(generation: generation, action: action, slot: slot,
                               name: "Fixture \(slot)", email: "key\(slot)@example.invalid")
            try await service.change(JSONEncoder().encode(edit))
        }
        let results = dir.appendingPathComponent("results")
        try FileManager.default.createDirectory(at: results, withIntermediateDirectories: false)
        var fingerprints = [Int: String]()
        for slot in 1...2 {
            try await change("generate", slot)
            let state = try await snapshot(slot)
            guard let pub = state.configuration.publicKeys[GPGConfiguration.account(slot)],
                  let fingerprint = state.fingerprints[slot] else { throw AuthorizationFailure("Missing key") }
            try pub.write(to: results.appendingPathComponent("\(slot).asc"), atomically: true, encoding: .utf8)
            fingerprints[slot] = fingerprint
        }
        var launcher: String?
        func assign(_ slot: Int?) throws {
            guard let launcher else { throw AuthorizationFailure("Missing signing launcher") }
            var settings = try LauncherSettings.load()
            var prefs = LauncherPreferences(name: "Fixture", path: Bundle.main.bundlePath)
            prefs.automaticSigningSlot = slot
            settings.launchers[launcher] = slot == nil ? nil : prefs
            settings.revision = UUID()
            try LauncherSettings.store.write(JSONEncoder().encode(settings), account: "settings")
            gate.closeApprovalWindows()
        }
        var active = [ActiveGrant]()
        gate.grantsChanged = { active = $0 }
        func sign(_ name: String, selector: String? = nil, choose: Int? = nil, decision: String? = nil,
                  expected: Int? = nil, outside: Bool = false) async throws {
            let proc = Process(), input = Pipe(), output = Pipe()
            proc.executableURL = outside ? dir.appendingPathComponent("outside") : client
            proc.arguments = ["-bsau", selector ?? "Fixture <fixture@example.invalid>"]
            proc.standardInput = input
            proc.standardOutput = output
            let payload = Data(("Synthetic " + name + "\n").utf8)
            try proc.run()
            defer { if proc.isRunning { proc.terminate() } }
            try input.fileHandleForWriting.write(contentsOf: payload)
            try input.fileHandleForWriting.close()
            var prompted = false
            for _ in 0..<200 where proc.isRunning {
                if let request = gate.pendingSummaries.first {
                    guard !prompted, let decision else { throw AuthorizationFailure("Unexpected prompt for " + name) }
                    prompted = true
                    if launcher == nil { launcher = request.launcherRequirement }
                    var id = request.id
                    if selector != nil { try check(request.signingKeys?.isEmpty != false, "Explicit key can be changed") }
                    if let choose {
                        try gate.changeSigningKey(id: id, slot: choose, revision: gate.credentialRevision)
                        guard let fresh = gate.pendingSummaries.first, fresh.id != id, fresh.signingSlot == choose else {
                            throw AuthorizationFailure("Selection did not restart review")
                        }
                        do {
                            try await gate.decide(id: id, action: "allowOnce", configuration: nil)
                            throw AuthorizationFailure("Old review accepted")
                        } catch let error as AuthorizationFailure where error.message == "Request is no longer pending." {}
                        id = fresh.id
                    }
                    if decision == "invalidate" {
                        try await change("rename", 1)
                        do {
                            try await gate.decide(id: id, action: "allowOnce", configuration: nil)
                            throw AuthorizationFailure("Stale decision succeeded")
                        } catch let e as AuthorizationFailure where e.message == "GPG settings or authentication changed." ||
                              e.message == "Request is no longer pending." {}
                        continue
                    }
                    do { try await gate.decide(id: id, action: decision, configuration: nil) }
                    catch let error as AuthorizationFailure where decision == "deny" && error.message.contains("You denied") {}
                }
                try await Task.sleep(for: .milliseconds(50))
            }
            try check(!proc.isRunning && prompted == (decision != nil), "Prompt mismatch: " + name)
            let signature = output.fileHandleForReading.readDataToEndOfFile()
            if let expected {
                try check(proc.terminationStatus == 0 && !signature.isEmpty, "Signing failed: " + name)
                let base = results.appendingPathComponent("\(expected)-\(name)")
                try payload.write(to: base.appendingPathExtension("data"))
                try signature.write(to: base.appendingPathExtension("sig"))
            } else {
                try check(proc.terminationStatus != 0 && signature.isEmpty, "Unexpected signature: " + name)
            }
            print("passed", name)
        }
        try await sign("deny", decision: "deny")
        try await sign("default", decision: "allowOnce", expected: 1)
        try await sign("switched", choose: 2, decision: "allowOnce", expected: 2)
        try await sign("explicit", selector: fingerprints[2], decision: "allowOnce", expected: 2)
        try await sign("unknown", selector: String(repeating: "F", count: 40))
        try await sign("outside", outside: true)
        try assign(2)
        try await sign("automatic", expected: 2)
        let git = Process()
        git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        git.currentDirectoryURL = dir.appendingPathComponent("client")
        git.arguments = ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                         "-c", "gpg.format=openpgp", "-c", "gpg.program=" + client.path,
                         "commit", "--allow-empty", "-S", "-m", "Signing permission fixture"]
        try git.run()
        defer { if git.isRunning { git.terminate() } }
        for _ in 0..<200 where git.isRunning {
            try check(gate.pendingSummaries.isEmpty, "Assigned Git launcher prompted")
            try await Task.sleep(for: .milliseconds(50))
        }
        try check(!git.isRunning && git.terminationStatus == 0, "Git commit failed")
        print("passed signed Git commit")
        try await sign("explicit-other", selector: fingerprints[1], decision: "deny")
        try assign(nil)
        try await sign("changed-during-review", decision: "invalidate")
        try await sign("unassigned", decision: "allowTimed", expected: 1)
        try check(active.count == 1, "Timed grant missing")
        try await sign("new-payload", expected: 1)
        try await sign("other-slot", selector: fingerprints[2], decision: "deny")
        guard let grant = active.first else { throw AuthorizationFailure("Lost original grant") }
        try gate.controlTemporary(grant.id, action: "end")
        try await sign("revoked", decision: "deny")
        try assign(2)
        try await change("delete", 2)
        try await sign("deleted", selector: fingerprints[2])
        try await sign("after-delete", decision: "allowOnce", expected: 1)
    }
}
