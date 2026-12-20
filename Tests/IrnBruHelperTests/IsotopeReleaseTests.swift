import Foundation
import Testing
@testable import IrnBruHelper
import IrnBruInstallation

private func fixture(_ changes: [String: Any] = [:], tool: ManagedPackage = .doctl) throws -> Catalog {
    var fields: [String: Any] = [
        "schema": 1, "package": tool.rawValue, "repository": tool.isotopeRepository!,
        "release": "v2.9.0+bru.10", "revision": 10, "artifact": tool.rawValue + "-darwin-arm64.tar.gz",
        "size": 1024, "sha256": String(repeating: "a", count: 64),
        "identifier": "dev.mxcl.irnbru." + tool.rawValue, "team": "ZU76A67LGU",
        "architecture": "arm64", "minimum_macos": "27.0",
        "approval_service": "dev.mxcl.irnbru." + tool.rawValue + "-approval",
        "cdhash": String(repeating: "b", count: 40), "source_commit": String(repeating: "c", count: 40)
    ]
    fields.merge(changes) { _, new in new }
    let data = try JSONSerialization.data(withJSONObject: fields)
    return try JSONDecoder().decode(IsotopeRelease.self, from: data).candidate(for: tool)
}

@Test func releaseIdentityCannotBeRedirectedOrRelabeled() throws {
    let invalid: [String: Any] = [
        "schema": 2, "package": "az", "repository": "elsewhere/doctl",
        "release": "v2.9.0+bru.10/../other", "revision": 9, "artifact": "../doctl",
        "size": 134217729, "sha256": "xyz", "identifier": "dev.mxcl.irnbru.az",
        "team": "OTHER", "architecture": "x86_64", "minimum_macos": "99.0",
        "approval_service": "other", "cdhash": "short", "source_commit": "short"
    ]
    for (field, value) in invalid {
        #expect(throws: (any Error).self) { try fixture([field: value]) }
    }
    for version in ["v2.8.0+bru.10", "v2.10.0-rc.1+bru.10", "v2.9.0+bru.010", "v2.9.0-irnbru.1+bru.10"] {
        #expect(throws: (any Error).self) { try fixture(["release": version]) }
    }
    #expect(throws: (any Error).self) { try fixture(["release": "v5.90.8-irnbru.1", "revision": 1], tool: .railway) }
    let live = try fixture()
    #expect(throws: (any Error).self) { try ManagedPackage.az.validate(live) }
    #expect(throws: (any Error).self) { try ManagedPackage.doctl.validate(Catalog(digest: live.digest, version: "3.0.0", size: live.size, isotope: live.isotope)) }
}

@Test func releaseDiscoveryHandlesFreshRevisionAndOfflineRestart() async throws {
    let pin = SignedCLIPackage.doctl.catalog
    #expect(pin.displayVersion == "2.9.0+bru.4")
    let live = try fixture()
    #expect(live.version == "2.9.0+bru.10")
    #expect(live.isotope?.url == "https://github.com/irnbru-pm/doctl/releases/download/v2.9.0+bru.10/doctl-darwin-arm64.tar.gz")
    let cf = try fixture(["release": "v1.0.0-rc.4+bru.10"], tool: .cf)
    #expect(cf.displayVersion == "1.0.0-rc.4+bru.10")
    let lookup = ToolReleases { _ in live }
    let fresh = InstallationState(installed: nil, candidate: pin)
    #expect(try await lookup.resolve(fresh, for: .doctl).candidate == live)
    let installed = InstallationState(installed: pin, candidate: pin)
    let upgrade = try await lookup.resolve(installed, for: .doctl)
    #expect(upgrade.updateAvailable && !upgrade.automaticEligible)
    let encoded = try JSONEncoder().encode(live)
    let active = try JSONDecoder().decode(Catalog.self, from: encoded)
    try ManagedPackage.doctl.validate(active)
    let restarted = InstallationState(installed: active, candidate: pin)
    let offline = ToolReleases { _ in throw URLError(.notConnectedToInternet) }
    #expect(try await offline.resolve(fresh, for: .doctl).candidate == pin)
    let state = try await offline.resolve(restarted, for: .doctl)
    #expect(state.candidate == live && !state.updateAvailable && state.discoveryError != nil)
    let replay = try fixture(["release": "v2.9.0-irnbru.9", "revision": 9, "sha256": String(repeating: "d", count: 64)])
    #expect(try restarted.selecting(replay, for: .doctl).candidate == live)
    #expect(ManagedPackage.aws.manifestURL == nil && ManagedPackage.jq.manifestURL == nil)
}

@Test func hogRequiresFullSHA256GitIDsAndStandardCodeHashes() throws {
    let commit = String(repeating: "c", count: 64)
    _ = try fixture(["source_commit": commit], tool: .hog)
    #expect(throws: (any Error).self) { try fixture(tool: .hog) }
    #expect(throws: (any Error).self) { try fixture(["source_commit": commit, "cdhash": commit], tool: .hog) }
}
