import Testing
@testable import IrnBruInstallation

@Test func managedPackagesBindReviewedSourcesAndCandidates() {
    #expect(ManagedPackage(rawValue: "homebrew/core/gh") == nil)
    #expect(ManagedPackage(rawValue: "../jq") == nil)
    #expect(ManagedPackage.gh.candidate == Catalog.current)
    #expect(ManagedPackage.jq.candidate == nil)
    #expect(ManagedPackage.gh.source == "IrnBru Isotope")
    #expect(ManagedPackage.gcloud.source == "Vendor")
    #expect(ManagedPackage.az.source == "IrnBru Isotope")
    #expect(ManagedPackage.jq.source == "Homebrew core")
    #expect(ManagedPackage.gh.command == "/opt/bru/bin/gh")
    #expect(ManagedPackage.jq.command == "/opt/bru/bin/jq")
}
@Test func oldPrefixDoesNotEstablishManagedTargetIdentity() {
    #expect(throws: (any Error).self) { try InstallationStore.validateManagedExecutable("/opt/av/av5/gh/" + Catalog.current.digest + "/gh") }
    #expect(throws: (any Error).self) { try InstallationStore.validateAWSExecutable("/opt/av/av5/aws/" + String(repeating: "a", count: 64) + "/aws") }
    #expect(throws: (any Error).self) { try InstallationStore.validateAWSLauncher("/opt/av/av5/aws-launchers/" + AWSCatalog.launcherDigest + "/aws") }
}

@Test func intermediatePrefixDoesNotEstablishManagedTargetIdentity() {
    #expect(throws: (any Error).self) { try InstallationStore.validateManagedExecutable("/opt/irnbru/gh/" + Catalog.current.digest + "/gh") }
    #expect(throws: (any Error).self) { try InstallationStore.validateAWSExecutable("/opt/irnbru/aws/" + String(repeating: "a", count: 64) + "/aws") }
    #expect(throws: (any Error).self) { try InstallationStore.validateAWSLauncher("/opt/irnbru/aws-launchers/" + AWSCatalog.launcherDigest + "/aws") }
}

@Test func retiredStoresCannotAuthorizeCredentialUse() {
    #expect(throws: (any Error).self) { try InstallationStore.validateManagedExecutable("/opt/bru/gh/" + Catalog.current.digest + "/gh") }
    #expect(throws: (any Error).self) { try InstallationStore.validateAWSExecutable("/opt/bru/aws/" + String(repeating: "a", count: 64) + "/aws") }
    #expect(throws: (any Error).self) { try InstallationStore.validateAWSLauncher("/opt/bru/aws-launchers/" + AWSCatalog.launcherDigest + "/aws") }
}

@Test func awsUsesTheManagedVendorCatalog() {
    let aws = ManagedPackage(rawValue: "aws")
    #expect(aws?.candidate == nil)
    #expect(aws?.command == "/opt/bru/bin/aws")
    #expect(aws?.source == "Vendor")
    for alias in ["aws", "awscli"] {
        #expect(ManagedPackage(installName: alias) == aws)
        #expect(ManagedPackage(installName: alias)?.candidate == nil)
    }
    #expect(ManagedPackage(installName: "aws-vault") == nil)
    #expect(ManagedPackage(installName: "jq")?.candidate == nil)
    #expect(ManagedPackage(installName: "gh")?.candidate == Catalog.current)
}
