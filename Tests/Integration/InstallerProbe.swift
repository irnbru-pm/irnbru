import Foundation

// NSXPCConnection supports concurrent sends; the probe keeps one connection alive.
private struct ProbeConnection: @unchecked Sendable { let connection: NSXPCConnection }

@main enum InstallerProbe {
    static func main() { run() }
    nonisolated static func run() {
        let operation = CommandLine.arguments.dropFirst().first ?? "status"
        let connection = NSXPCConnection(machServiceName: InstallationIdentity.service, options: .privileged)
        connection.setCodeSigningRequirement(InstallationIdentity.requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: InstallationService.self)
        connection.activate()
        let proxy = connection.remoteObjectProxyWithErrorHandler { error in
            print("XPC rejected: \(error.localizedDescription)")
            exit(operation == "reject" ? 0 : 1)
        } as! InstallationService
        let reply: @Sendable (String?, String?) -> Void = { result, error in
            switch operation {
            case "reject": print("ERROR: unauthorized client reached installer"); exit(1)
            case "remove":
                guard result == nil, error?.contains("Removal and generation cleanup remain disabled") == true else { exit(1) }
                print("Removal refused by privileged service")
            case "invalid-install", "invalid-aws":
                guard result == nil, error?.contains("reviewed catalog") == true else { exit(1) }
                print("Invalid package refused by privileged service")
            default:
                guard let result, result.hasPrefix("Installed"), error == nil else { print(error ?? "Missing installation"); exit(1) }
                print("Authenticated installer: \(result)")
            }
            exit(0)
        }
        let retained = ProbeConnection(connection: connection)
        switch operation {
        case "jq-state":
            proxy.jqInstallationState { data, error in
                guard error == nil, let data, data.count <= 8192,
                      let state = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      state["candidate"] != nil else { print(error ?? "Invalid jq state"); exit(1) }
                print("Authenticated jq installation state: passed"); exit(0)
            }
        case "invalid-jq":
            proxy.installJQ(candidate: "../../invalid") { result, error in
                guard result == nil, error?.contains("candidate changed") == true else { print(error ?? "Invalid jq accepted"); exit(1) }
                print("Invalid jq candidate refused by privileged service"); exit(0)
            }
        case "aws-state", "aws-stale":
            proxy.awsInstallationState { data, error in
                guard error == nil, let data, data.count <= 8192,
                      let state = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let candidate = state["candidate"] as? [String: Any], let digest = candidate["digest"] as? String,
                      let installed = state["installed"] as? [String: Any], installed["version"] as? String == "2.39.3" else { print(error ?? "Invalid AWS state"); exit(1) }
                if operation == "aws-state" { print("Authenticated AWS installation state: passed"); exit(0) }
                let next = retained.connection.remoteObjectProxyWithErrorHandler { _ in exit(1) } as! InstallationService
                next.publishAWS(digest: digest, replacing: String(repeating: "a", count: 64)) { result, error in
                    guard result == nil, error?.contains("AWS installation changed") == true else { print(error ?? "Stale AWS update was not rejected"); exit(1) }
                    print("Stale AWS update refused by privileged service"); exit(0)
                }
            }
        case "invalid-aws": proxy.publishAWS(digest: "../../invalid", replacing: "", reply: reply)
        case "remove": proxy.removeGH(digest: "probe", reply: reply)
        case "invalid-install": proxy.installGH(Data("invalid".utf8), digest: "../../invalid", reply: reply)
        default: proxy.status(reply: reply)
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { print("ERROR: probe timed out"); exit(2) }
        RunLoop.main.run()
    }
}
