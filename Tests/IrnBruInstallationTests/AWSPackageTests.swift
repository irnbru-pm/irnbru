import Foundation
import Testing
@testable import IrnBruInstallation

func signedVendorFixture() throws -> Data {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return try Data(contentsOf: root.appendingPathComponent("Native/bru/preparation/core-post-install/pins.cms"))
}

@Test func vendorReleasesRejectModifiedCatalog() throws {
    var cms = try signedVendorFixture()
    cms[try #require(cms.range(of: Data("packageDigest".utf8))).lowerBound] ^= 1
    #expect(throws: (any Error).self) { try AWSCatalog(cms: cms) }
    #expect(throws: (any Error).self) { try VendorCatalog(cms: cms) }
}

@Test func awsPackageRejectsUnreviewedBytes() throws {
    let aws = try AWSCatalog(cms: signedVendorFixture())
    for data in [Data(), Data("not the pinned AWS installer".utf8)] {
        #expect(throws: (any Error).self) { try aws.validatePackage(data) }
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["BRU_AWS_TEST_ROOT"] != nil))
func signedAWSReleasePublishesVerifiedTree() throws {
    let root = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["BRU_AWS_TEST_ROOT"]))
    let release = try AWSCatalog(cms: signedVendorFixture())
    try release.validatePackage(Data(contentsOf: root.appendingPathComponent("aws.pkg")))
    let temp = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
    defer { free(temp) }
    let base = URL(fileURLWithPath: String(cString: temp)).appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: base) }
    let store = try InstallationStore(base: base, owner: getuid(), catalog: .current, verify: { _ in })
    let launcher = try Data(contentsOf: root.appendingPathComponent("IrnBruAWS"))
    _ = try store.publishAWS(source: root.appendingPathComponent("expanded/aws-cli.pkg/Payload/aws-cli"),
                             release: release, launcher: launcher, replacing: nil, isRunning: { _ in false })
    let state = try store.awsState(release)
    #expect(state.installed?.digest == release.candidate.digest)
    #expect(state.installed?.version == release.version)
    #expect(!state.updateAvailable)
}
