import Foundation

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
            case "invalid-install":
                guard result == nil, error?.contains("reviewed catalog") == true else { exit(1) }
                print("Invalid package refused by privileged service")
            default:
                guard let result, result.hasPrefix("Installed"), error == nil else { print(error ?? "Missing installation"); exit(1) }
                print("Authenticated installer: \(result)")
            }
            exit(0)
        }
        switch operation {
        case "remove": proxy.removeGH(digest: "probe", reply: reply)
        case "invalid-install": proxy.installGH(Data("invalid".utf8), digest: "../../invalid", reply: reply)
        default: proxy.status(reply: reply)
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { print("ERROR: probe timed out"); exit(2) }
        RunLoop.main.run()
    }
}
