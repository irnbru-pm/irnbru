import Foundation
import ServiceManagement

public enum InstallerRegistration {
    public static func registerIfNeeded(status: SMAppService.Status, register: () throws -> Void) throws {
        // A fresh bundled daemon can report notFound before it has a BTM record.
        // Let register() validate the bundle and report any actual setup error.
        switch status {
        case .notRegistered, .notFound: try register()
        case .enabled, .requiresApproval: break
        @unknown default: throw CocoaError(.featureUnsupported)
        }
    }
}
