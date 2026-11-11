import Testing
@testable import AV5Installation

@Test func managedPackagesBindReviewedSourcesAndCandidates() {
    #expect(ManagedPackage(rawValue: "homebrew/core/gh") == nil)
    #expect(ManagedPackage(rawValue: "../jq") == nil)
    #expect(ManagedPackage(rawValue: "aws") == nil)
    #expect(ManagedPackage.gh.candidate == Catalog.current)
    #expect(ManagedPackage.jq.candidate == nil)
    #expect(ManagedPackage.gh.source == "Automic Vault Isotope")
    #expect(ManagedPackage.jq.source == "Homebrew core")
    #expect(ManagedPackage.gh.command == "/opt/bru/bin/gh")
    #expect(ManagedPackage.jq.command == "/opt/bru/bin/jq")
}
@Test func oldPrefixDoesNotEstablishManagedTargetIdentity() {
    #expect(throws: (any Error).self) { try InstallationStore.validateManagedExecutable("/opt/av/av5/gh/" + Catalog.current.digest + "/gh") }
    #expect(throws: (any Error).self) { try InstallationStore.validateAWSExecutable("/opt/av/av5/aws/" + AWSCatalog.manifestDigest + "/aws") }
    #expect(throws: (any Error).self) { try InstallationStore.validateAWSLauncher("/opt/av/av5/aws-launchers/" + AWSCatalog.launcherDigest + "/aws") }
}

@Test func intermediatePrefixDoesNotEstablishManagedTargetIdentity() {
    #expect(throws: (any Error).self) { try InstallationStore.validateManagedExecutable("/opt/irnbru/gh/" + Catalog.current.digest + "/gh") }
    #expect(throws: (any Error).self) { try InstallationStore.validateAWSExecutable("/opt/irnbru/aws/" + AWSCatalog.manifestDigest + "/aws") }
    #expect(throws: (any Error).self) { try InstallationStore.validateAWSLauncher("/opt/irnbru/aws-launchers/" + AWSCatalog.launcherDigest + "/aws") }
}

@Test func retiredStoresCannotAuthorizeCredentialUse() {
    #expect(throws: (any Error).self) { try InstallationStore.validateManagedExecutable("/opt/bru/gh/" + Catalog.current.digest + "/gh") }
    #expect(throws: (any Error).self) { try InstallationStore.validateAWSExecutable("/opt/bru/aws/" + AWSCatalog.manifestDigest + "/aws") }
    #expect(throws: (any Error).self) { try InstallationStore.validateAWSLauncher("/opt/bru/aws-launchers/" + AWSCatalog.launcherDigest + "/aws") }
}
