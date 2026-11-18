import ServiceManagement
import Testing
@testable import IrnBruCore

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
    #expect(InstallationIdentity.service == "dev.mxcl.irnbru.bru-installer")
    #expect(InstallationIdentity.command == "/opt/bru/bin/gh")
}
