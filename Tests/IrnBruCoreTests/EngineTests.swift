import Foundation
import Security
import Synchronization
import Testing
@testable import IrnBruCore

@Test func rejectsUnsupportedVersionBeforeMutation() async throws {
    let writes = Mutex(0)
    let engine = Engine(loginEnabled: { false }) { _ in writes.withLock { $0 += 1 } }
    await #expect(throws: IPCError.unsupportedVersion) {
        try await engine.setLoginEnabled(true, version: 999)
    }
    #expect(writes.withLock { $0 } == 0)
    let state = try EngineSnapshot.decode(await engine.snapshot(version: 1))
    #expect(!state.loginEnabled)
    #expect(!state.credentialOperationsAvailable)
}

@Test func failedPersistenceDoesNotChangeModel() async throws {
    let engine = Engine(loginEnabled: { false }) { _ in throw CocoaError(.fileWriteNoPermission) }
    await #expect(throws: (any Error).self) {
        try await engine.setLoginEnabled(true, version: 1)
    }
    let state = try EngineSnapshot.decode(await engine.snapshot(version: 1))
    #expect(!state.loginEnabled)
}

@Test func snapshotRejectsMalformedOversizedAndIncompatibleData() throws {
    #expect(throws: (any Error).self) { try EngineSnapshot.decode(Data("{}".utf8)) }
    #expect(throws: IPCError.invalidSnapshot) { try EngineSnapshot.decode(Data(repeating: 0, count: 4097)) }
    let data = try JSONEncoder().encode(EngineSnapshot(processID: 1, startedAt: Date(), loginEnabled: true))
    let incompatible = Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"version\":1", with: "\"version\":2").utf8)
    #expect(throws: IPCError.invalidSnapshot) { try EngineSnapshot.decode(incompatible) }
}

@Test func signingRequirementsCompileAndRejectThisUnsignedTestProcess() throws {
    var own: SecCode?
    #expect(SecCodeCopySelf([], &own) == errSecSuccess)
    for identifier in [Identity.app, Identity.helper] {
        var requirement: SecRequirement?
        #expect(SecRequirementCreateWithString(Identity.requirement(for: identifier) as CFString, [], &requirement) == errSecSuccess)
        let code = try #require(own)
        let parsed = try #require(requirement)
        #expect(SecCodeCheckValidity(code, [], parsed) != errSecSuccess)
    }
}

@Test func launchAgentIsSeparateAndNotKeptAlive() throws {
    let agent = LaunchAgent(appURL: URL(fileURLWithPath: "/Applications/IrnBru.app"))
    let plist = try #require(PropertyListSerialization.propertyList(from: agent.plist, format: nil) as? [String: Any])
    #expect(plist["Label"] as? String == Identity.service)
    #expect(plist["AssociatedBundleIdentifiers"] as? String == Identity.app)
    #expect(plist["KeepAlive"] == nil)
    #expect(plist["RunAtLoad"] as? Bool == true)
    #expect(plist["ProgramArguments"] as? [String] == [agent.helperURL.path])
    #expect(plist["MachServices"] as? [String: Bool] == [PackageIdentity.service: true, Identity.service: true, "dev.mxcl.irnbru.approval": true, "dev.mxcl.irnbru.az-approval": true, "dev.mxcl.irnbru.doctl-approval": true, "dev.mxcl.irnbru.vercel-approval": true, "dev.mxcl.irnbru.firebase-approval": true, "dev.mxcl.irnbru.hog-approval": true, "dev.mxcl.irnbru.supabase-approval": true, "dev.mxcl.irnbru.keyring-approval": true, "dev.mxcl.irnbru.railway-approval": true, "dev.mxcl.irnbru.fly-approval": true, "dev.mxcl.irnbru.cf-approval": true, "dev.mxcl.irnbru.gcloud-approval": true, "dev.mxcl.irnbru.aws": true, "dev.mxcl.irnbru.gpg": true, "dev.mxcl.irnbru.scripts": true])
}

@Test func loginDefaultsWaitForSuccessfulSetup() {
    for verified in [false, true] {
        for registered in [false, true] {
            for explicit in [true, false] {
                #expect(LaunchAgent.desiredLogin(explicit: explicit, registered: registered, installerVerified: verified) == explicit)
            }
            #expect(LaunchAgent.desiredLogin(explicit: nil, registered: registered, installerVerified: verified) == (registered || verified))
        }
    }
}

@Test func runningEngineReportsLoginRegisteredAfterStartup() async throws {
    let registered = Mutex(false)
    let engine = Engine(loginEnabled: { registered.withLock { $0 } }) { _ in }
    let initial = try await engine.snapshot(version: EngineSnapshot.protocolVersion)
    #expect(try !EngineSnapshot.decode(initial).loginEnabled)
    registered.withLock { $0 = true }
    let updated = try await engine.snapshot(version: EngineSnapshot.protocolVersion)
    #expect(try EngineSnapshot.decode(updated).loginEnabled)
}
