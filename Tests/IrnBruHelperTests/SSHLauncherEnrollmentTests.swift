import Foundation
import Testing
@testable import IrnBruAuthorization
@testable import IrnBruHelper

@Test @MainActor func sshLauncherEnrollmentAppearsOnTheSelectedKeyOnly() {
    let keys = ["legacy", UUID().uuidString].map { SSHAgentCredential(id: $0, name: $0, publicKey: "") }
    let gates = keys.map { ToolApprovals(tool: .ssh, sshCredential: $0) }
    defer { for gate in gates { gate.cancelAll() } }

    for key in keys {
        var settings = LauncherSettings()
        settings.launchers["terminal"] = LauncherPreferences(name: "Terminal", path: "")
        settings.addReference("terminal", to: key.gateID)
        for (credential, gate) in zip(keys, gates) {
            let policy = gate.policy.includingEnrollments(in: settings, gate: gate.gateID)
            #expect((policy.launchers["terminal"] != nil) == (credential.id == key.id))
        }
    }
}
