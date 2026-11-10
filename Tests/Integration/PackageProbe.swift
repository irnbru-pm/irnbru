import Foundation

@main enum PackageProbe {
    static func main() { run() }
    nonisolated static func run() {
        let mode = CommandLine.arguments.dropFirst().first ?? "status"
        let connection = NSXPCConnection(machServiceName: mode == "management" ? Identity.service : PackageIdentity.service)
        connection.setCodeSigningRequirement(Identity.requirement(for: Identity.helper))
        connection.remoteObjectInterface = NSXPCInterface(with: (mode == "management" || mode == "escape") ? EngineService.self : PackageService.self)
        connection.activate()
        let rejected = mode == "reject" || mode == "management" || mode == "escape"
        let proxy = connection.remoteObjectProxyWithErrorHandler { _ in exit(rejected ? 0 : 1) }
        if mode == "management" || mode == "escape" {
            (proxy as! EngineService).snapshot(version: 1) { _, _ in exit(1) }
        } else if mode == "stale" {
            (proxy as! PackageService).installPackage("jq", candidate: String(repeating: "0", count: 64)) { result, error in
                exit(result == nil && error?.contains("changed candidate") == true ? 0 : 1)
            }
        } else {
            (proxy as! PackageService).packageInstallationState("unsupported-package") { data, error in
                exit(!rejected && data == nil && error == "Unsupported package." ? 0 : 1)
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { exit(2) }
        RunLoop.main.run()
    }
}
