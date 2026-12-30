import Foundation

// NSXPCConnection supports concurrent sends; the probe keeps one connection alive.
private struct ProbeConnection: @unchecked Sendable { let connection: NSXPCConnection }

@main enum InstallerProbe {
    static func main() { run() }
    nonisolated static func run() {
        let operation = CommandLine.arguments.dropFirst().first ?? "status"
        let maintenance = operation == "wrong-maintenance"
        let lifecycle = maintenance || ["generation", "refresh", "reject-lifecycle", "stale-refresh", "stale-homebrew", "wrong-retirement"].contains(operation)
        let service = maintenance ? InstallationIdentity.maintenance : lifecycle ? InstallationIdentity.lifecycle : InstallationIdentity.service
        let connection = NSXPCConnection(machServiceName: service, options: .privileged)
        connection.setCodeSigningRequirement(InstallationIdentity.requirement)
        connection.remoteObjectInterface = lifecycle
            ? NSXPCInterface(with: InstallerLifecycleService.self)
            : NSXPCInterface(with: InstallationService.self)
        connection.activate()
        let peer = connection.remoteObjectProxyWithErrorHandler { error in
            print("XPC rejected: \(error.localizedDescription)")
            exit(operation.hasPrefix("reject") ? 0 : 1)
        }
        if lifecycle {
            let app = peer as! InstallerLifecycleService
            let denied: @Sendable (String?) -> Void = { error in
                let expected = ["stale-refresh": "installer changed", "stale-homebrew": "Homebrew directory changed",
                                "wrong-retirement": "Wrong installer service", "wrong-maintenance": "Wrong installer service"]
                guard let message = expected[operation], error?.contains(message) == true else {
                    print(error ?? "Unexpected success"); exit(1)
                }
                print("Refused \(operation)"); exit(0)
            }
            switch operation {
            case "refresh":
                let retained = ProbeConnection(connection: connection)
                app.generation { generation in
                    guard !generation.isEmpty else { exit(1) }
                    let next = retained.connection.remoteObjectProxyWithErrorHandler { _ in exit(1) } as! InstallerLifecycleService
                    next.refreshCLI(expectedGeneration: generation) { error in
                        if let error { print(error); exit(1) }
                        print("Refreshed bundled CLI"); exit(0)
                    }
                }
            case "stale-refresh": app.refreshCLI(expectedGeneration: UUID().uuidString, reply: denied)
            case "stale-homebrew": app.trashHomebrew(expectedInode: 0, reply: denied)
            case "wrong-retirement", "wrong-maintenance": app.waitForIdle(retiring: !maintenance, reply: denied)
            default: app.generation { value in
                guard operation == "generation", !value.isEmpty else { exit(1) }
                print("Authenticated lifecycle service"); exit(0)
            }
            }
        } else {
            sendPackageRequest(peer as! InstallationService, connection: connection, operation: operation)
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { print("ERROR: probe timed out"); exit(2) }
        RunLoop.main.run()
    }

    private static func sendPackageRequest(_ proxy: InstallationService, connection: NSXPCConnection, operation: String) {
        let reply: @Sendable (String?, String?) -> Void = { result, error in
            switch operation {
            case "reject": print("ERROR: unauthorized client reached installer"); exit(1)
            case "invalid-install", "invalid-aws":
                let expected = operation == "invalid-install" ? "Invalid signed CLI candidate" : "catalog signature"
                guard result == nil, error?.contains(expected) == true else { print(error ?? "Unexpected success"); exit(1) }
                print("Invalid package refused by privileged service")
            default:
                guard let result, result.hasPrefix("Installed"), error == nil else { print(error ?? "Missing installation"); exit(1) }
                print("Authenticated installer: \(result)")
            }
            exit(0)
        }
        let retained = ProbeConnection(connection: connection)
        switch operation {
        case "missing-job", "unoffered-hook":
            let hook = operation == "unoffered-hook" ? "invalid" : ""
            proxy.approveBottleStep(UUID().uuidString, digest: String(repeating: "0", count: 64), hooks: hook) { data, error in
                let expected = hook.isEmpty ? "No prepared installation" : "Invalid post-install selection"
                guard data == nil, error?.contains(expected) == true else { print(error ?? "Unexpected success"); exit(1) }
                print("Refused \(operation)"); exit(0)
            }
        case "inventory":
            proxy.bottleInventory { data, error in
                guard data != nil, error == nil else { print(error ?? "Missing inventory"); exit(1) }
                print("Authenticated inventory"); exit(0)
            }
        case "aws-state", "aws-stale":
            let cms = try! Data(contentsOf: URL(fileURLWithPath: "Native/bru/preparation/core-post-install/pins.cms"))
            proxy.awsInstallationState(catalog: cms) { data, error in
                guard error == nil, let data, data.count <= 8192,
                      let state = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let candidate = state["candidate"] as? [String: Any], let digest = candidate["digest"] as? String,
                      let installed = state["installed"] as? [String: Any], let version = candidate["version"] as? String, !version.isEmpty, installed["version"] is String else { print(error ?? "Invalid AWS state"); exit(1) }
                if operation == "aws-state" { print("Authenticated AWS installation state: passed"); exit(0) }
                let next = retained.connection.remoteObjectProxyWithErrorHandler { _ in exit(1) } as! InstallationService
                next.publishAWS(Data(), catalog: cms, digest: digest, replacing: String(repeating: "a", count: 64), allowRunning: false) { result, error in
                    guard result == nil, error?.contains("AWS installation changed") == true else { print(error ?? "Stale AWS update was not rejected"); exit(1) }
                    print("Stale AWS update refused by privileged service"); exit(0)
                }
            }
        case "invalid-aws": proxy.publishAWS(Data(), catalog: Data(), digest: "../../invalid", replacing: "", allowRunning: false, reply: reply)
        case "invalid-install":
            proxy.publishBundle(Data(), package: "invalid", review: Data(), replacing: "", allowRunning: false, reply: reply)
        default: proxy.status(reply: reply)
        }
    }
}
