import AppKit
import IrnBruCore
import ServiceManagement

extension InstallerRegistration {
    static func isSetupRequest(_ url: URL) -> Bool {
        url.absoluteString == "irnbru://setup-helper"
    }
    @MainActor static func setupAlert(status: SMAppService.Status) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = status == .enabled ? "Update Privileged Helper?" : "Enable Privileged Helper?"
        alert.informativeText = "bru couldn’t connect to the package service. Set up the privileged helper, then retry your command. No packages will be installed, upgraded or removed by this step."
        alert.addButton(withTitle: status == .requiresApproval ? "Open System Settings…" : actionTitle(status: status))
        alert.addButton(withTitle: "Cancel")
        return alert
    }

    static func actionTitle(status: SMAppService.Status) -> String {
        status == .enabled ? "Update Privileged Helper" : "Enable Privileged Helper…"
    }
    static var currentActionTitle: String {
        actionTitle(status: SMAppService.daemon(plistName: "dev.mxcl.irnbru.bru-installer.plist").status)
    }
}
