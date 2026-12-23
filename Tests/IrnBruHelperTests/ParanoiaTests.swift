import Testing
@testable import IrnBruAuthorization
@testable import IrnBruHelper

@Test @MainActor func paranoiaRefreshesUncommittedGatesEvenWithUnchangedTimers() {
    for tool in [CredentialTool.gh, .aws, .fly, .keyring, .ssh, .gpg] {
        let gate = ToolApprovals(tool: tool)
        defer { gate.cancelAll() }
        let id = tool.gateID(profile: "test")
        for preset in Paranoia.allCases {
            gate.setApprovalPreferences(KeychainDefaults(gatePreset: preset))
            let policy = gate.policy(for: id)
            #expect(policy.defaultAccess == preset.defaultAccess(for: tool))
            #expect(gate.policy(for: id).revision == policy.revision)
        }
    }
}
