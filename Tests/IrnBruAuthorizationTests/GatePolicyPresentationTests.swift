import Testing
@testable import IrnBruAuthorization

@Test func trackNeverAllowsUnknownAndDenialWins() {
    for tool in [CredentialTool.gh, .aws, .ssh, .gpg] {
        for access in GatePolicyRegions.levels(for: tool) + [.noAccess] {
            for denial in [SecretGateProtection?.none, .noAccess, .unknownOnly, .fullExceptSecretDumps] {
                let track = GatePolicyRegions(tool: tool, protection: access, denial: denial)
                #expect(track.allowEnd <= track.levels.count)
                #expect(track.denyStart <= track.columnCount)
                #expect(track.protection(at: 999) == track.levels.last)
                #expect(track.denial(at: track.columnCount) == nil)
                #expect(track.snappedBoundary(fraction: .nan) == 0)
                #expect(track.snappedBoundary(fraction: -1) == 0)
                #expect(track.snappedBoundary(fraction: 2) == track.columnCount)
            }
        }
    }
    let allDenied = GatePolicyRegions(tool: .gh, protection: .fullIncludingSecretDumps, denial: .noAccess)
    #expect(allDenied.denyStart == 0)
    let unknown = GatePolicyRegions(tool: .gh, protection: .fullIncludingSecretDumps, denial: .unknownOnly)
    #expect(unknown.allowEnd == unknown.denyStart)
    #expect(unknown.denial(at: unknown.denyStart) == .unknownOnly)
}

@Test func editingDenialPreservesInheritedAccessAndRuntimeSettings() throws {
    let original = LauncherRule(access: nil, runtime: .hardenedAllowingLibraryValidationDisabled, allowDetachedProcesses: true)
    let edited = GatePolicyChange.denial(.unknownOnly).applying(to: original)
    #expect(edited.access == nil)
    #expect(edited.runtime == original.runtime)
    #expect(edited.allowDetachedProcesses)
    #expect(edited.denial == .unknownOnly)
    let policy = GateConfiguration(launchers: ["launcher": original])
    let result = try GateEdit(revision: policy.revision, launcher: "launcher", rule: edited).applying(to: policy)
    #expect(result.defaultAccess == policy.defaultAccess)
    #expect(result.launchers["launcher"]?.access == nil)
    #expect(throws: (any Error).self) {
        try GateEdit(revision: policy.revision, launcher: "launcher", rule: edited).applying(to: result)
    }
}

@Test func signingDraftsKeepToolSpecificAllowedValues() throws {
    let original = LauncherRule(access: nil, runtime: .hardened)
    let ssh = GatePolicyChange.signing(access: .fullExceptSecretDumps, deny: false).applying(to: original)
    try GateConfiguration(defaultAccess: .noAccess, launchers: ["ssh": ssh]).validateSSH()
    let gpg = GatePolicyChange.signing(access: .readOnlyAndLocalWrites, deny: true).applying(to: original)
    try GateConfiguration(defaultAccess: .noAccess, launchers: ["gpg": gpg]).validateGPG()
    #expect(gpg.denial == .noAccess)
}
