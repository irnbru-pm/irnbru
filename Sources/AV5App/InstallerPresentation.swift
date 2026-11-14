import AV5Core
import ServiceManagement

extension InstallerRegistration {
    static func actionTitle(status: SMAppService.Status) -> String {
        status == .enabled ? "Update Privileged Helper…" : "Enable Privileged Helper…"
    }
    static var currentActionTitle: String {
        actionTitle(status: SMAppService.daemon(plistName: "dev.mxcl.irnbru.bru-installer.plist").status)
    }
}
