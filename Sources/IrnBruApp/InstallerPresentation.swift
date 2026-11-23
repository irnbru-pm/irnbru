import AppKit
import IrnBruCore
import ServiceManagement

extension InstallerRegistration {
    @MainActor static func refresh(_ service: SMAppService) async throws {
        let replacing = service.status == .enabled
        if replacing { try await service.unregister() }
        do {
            try InstallerRegistration.registerIfNeeded(status: service.status) { try service.register() }
        } catch {
            // SMAppService can finish unregister() before registration is ready.
            // Apple DTS: https://developer.apple.com/forums/thread/783539
            let failure = error as NSError
            guard replacing, failure.domain == SMAppServiceErrorDomain,
                  failure.code == 1, service.status != .requiresApproval else { throw error }
            try await Task.sleep(for: .seconds(2))
            try InstallerRegistration.registerIfNeeded(status: service.status) { try service.register() }
        }
    }

    static func isSetupRequest(_ url: URL) -> Bool {
        url.absoluteString == "irnbru://setup-helper"
    }
    @MainActor static func setupAlert(status: SMAppService.Status) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = status == .enabled ? "Repair Privileged Helper?" : "Enable Privileged Helper?"
        alert.informativeText = "bru couldn’t connect to the package service. Set up the privileged helper, then retry your command. No packages will be installed, upgraded or removed by this step."
        alert.addButton(withTitle: status == .requiresApproval ? "Open System Settings…" : actionTitle(status: status))
        alert.addButton(withTitle: "Cancel")
        return alert
    }

    static func actionTitle(status: SMAppService.Status) -> String {
        status == .enabled ? "Repair Privileged Helper" : "Enable Privileged Helper…"
    }
    static var currentActionTitle: String {
        actionTitle(status: SMAppService.daemon(plistName: "dev.mxcl.irnbru.bru-installer.plist").status)
    }
}
