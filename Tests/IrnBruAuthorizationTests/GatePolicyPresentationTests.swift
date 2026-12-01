import Testing
@testable import IrnBruAuthorization

@Test func trackNeverAllowsUnknownAndDenialWins() {
    for tool in [GatePolicyTool.gh, .aws, .ssh] {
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

@Test func editingDenialPreservesLauncherAccessAndRuntimeSettings() throws {
    let original = LauncherRule(access: .readOnly, runtime: .hardenedAllowingLibraryValidationDisabled, allowDetachedProcesses: true)
    let edited = GatePolicyChange.denial(.unknownOnly).applying(to: original)
    #expect(edited.access == .readOnly)
    #expect(edited.runtime == original.runtime)
    #expect(edited.allowDetachedProcesses)
    #expect(edited.denial == .unknownOnly)
    let policy = GateConfiguration(launchers: ["launcher": original])
    let result = try GateEdit(revision: policy.revision, launcher: "launcher", rule: edited).applying(to: policy)
    #expect(result.defaultAccess == policy.defaultAccess)
    #expect(result.launchers["launcher"]?.access == .readOnly)
    #expect(throws: (any Error).self) {
        try GateEdit(revision: policy.revision, launcher: "launcher", rule: edited).applying(to: result)
    }
}

@Test func sshTrackOrdersGitReadsPushesAndOtherSSH() {
    let regions = GatePolicyRegions(tool: .ssh, protection: .fullExceptSecretDumps, denial: .fullIncludingSecretDumps)
    #expect(regions.levels.map { GatePolicyRegions.title($0, tool: .ssh) } == ["Git reads", "Git pushes", "Other SSH"])
    #expect(regions.allowEnd == 2)
    #expect(regions.denyStart == 2)
}
