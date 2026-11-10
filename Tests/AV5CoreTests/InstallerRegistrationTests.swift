import ServiceManagement
import Testing
@testable import AV5Core

@Test func missingRegistrationAttemptsRegistration() throws {
    for status: SMAppService.Status in [.notRegistered, .notFound] {
        var attempted = false
        try InstallerRegistration.registerIfNeeded(status: status) { attempted = true }
        #expect(attempted)
    }
}

@Test func existingRegistrationDoesNotRepeatOrBypassApproval() throws {
    for status: SMAppService.Status in [.enabled, .requiresApproval] {
        var attempted = false
        try InstallerRegistration.registerIfNeeded(status: status) { attempted = true }
        #expect(!attempted)
    }
}

@Test func newPrefixUsesAnIsolatedInstallerEndpoint() {
    #expect(InstallationIdentity.service == "com.automicvault.av5.bru-installer")
    #expect(InstallationIdentity.command == "/opt/bru/bin/gh")
}
