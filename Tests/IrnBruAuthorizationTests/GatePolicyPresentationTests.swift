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

// Source baseline for #56. A saved access level cannot silently expand to a
// new operation class, even if an integration starts recognizing more verbs.
@Test func vaultAccessBoundaries() {
    let grants: [(SecretGateProtection, [SecretGateRequestClassification])] = [
        (.noAccess, []),
        (.readOnly, [.readOnly]),
        (.readOnlyAndLocalWrites, [.readOnly, .localWrite]),
        (.readOnlyAndUpdates, [.readOnly, .update]),
        (.fullExceptSecretDumps, [.readOnly, .localWrite, .update, .mutating]),
        (.fullIncludingSecretDumps, [.readOnly, .localWrite, .update, .mutating, .secretDump]),
        (.unknownOnly, [])
    ]
    #expect(grants.map(\.0) == SecretGateProtection.allCases)
    for (level, allowed) in grants {
        #expect(SecretGateRequestClassification.allCases.filter(level.allows) == allowed)
    }
    #expect(GatePolicyRegions.levels(for: .gh) == [.readOnly, .readOnlyAndLocalWrites, .fullExceptSecretDumps, .fullIncludingSecretDumps])
    for tool in [GatePolicyTool.aws, .az, .doctl, .vercel, .firebase, .hog, .supabase, .railway, .fly, .cf, .gcloud] {
        #expect(GatePolicyRegions.levels(for: tool) == [.readOnly, .fullExceptSecretDumps, .fullIncludingSecretDumps])
    }
}

@Test func pendingOperationMarkerUsesTheMinimumAllowBoundary() {
    func hint(_ tool: GatePolicyTool, _ classification: SecretGateRequestClassification, gitPush: Bool? = nil,
              operation: CredentialOperation = .use) -> GatePolicyHint {
        GatePolicyHint(tool: tool, operation: operation, classification: classification, gitPush: gitPush)
    }
    #expect(hint(.gh, .readOnly) == .allowThrough(.readOnly))
    #expect(hint(.gh, .localWrite) == .allowThrough(.readOnlyAndLocalWrites))
    #expect(hint(.aws, .localWrite) == .allowThrough(.fullExceptSecretDumps))
    #expect(hint(.gh, .mutating) == .allowThrough(.fullExceptSecretDumps))
    #expect(hint(.aws, .secretDump) == .allowThrough(.fullIncludingSecretDumps))
    #expect(hint(.keyring, .secretDump) == .allowThrough(.fullIncludingSecretDumps))
    #expect(hint(.gh, .unknown) == .unknown)
    #expect(hint(.gh, .unknown, operation: .save) == .credentialChange)
    #expect(hint(.gh, .unknown, operation: .delete) == .credentialChange)
    #expect(hint(.ssh, .mutating, gitPush: false) == .allowThrough(.readOnly))
    #expect(hint(.ssh, .mutating, gitPush: true) == .allowThrough(.fullExceptSecretDumps))
    #expect(hint(.ssh, .mutating) == .allowThrough(.fullIncludingSecretDumps))
}
