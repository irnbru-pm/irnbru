import Foundation
import Testing
@testable import IrnBruHelper
import IrnBruAuthorization

@Test(arguments: ["aws-install", "aws-update"])
func awsWarmupUsesManagedLauncherWithoutCredentials(operation: String) throws {
    let process = try #require(InstallationClient.awsWarmup(operation: operation, result: "Installed", failure: nil))
    #expect(process.executableURL?.path == "/opt/bru/bin/aws")
    #expect(process.arguments == ["--version"])
    #expect(AWSInvocation.isMetadata(process.arguments ?? []))
    #expect(process.environment == ["HOME": "/var/empty", "PATH": "/usr/bin:/bin"])
    #expect(process.currentDirectoryURL?.path == "/")
}

@Test func awsWarmupRequiresSuccessfulPublication() {
    #expect(InstallationClient.awsWarmup(operation: "aws-install", result: nil, failure: "Failed") == nil)
    #expect(InstallationClient.awsWarmup(operation: "aws-update", result: nil, failure: nil) == nil)
    #expect(InstallationClient.awsWarmup(operation: "install", result: "Installed", failure: nil) == nil)
}
