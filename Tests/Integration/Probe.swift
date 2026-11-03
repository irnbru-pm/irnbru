import Foundation

@main enum Probe {
    static func main() { run() }
    nonisolated static func run() {
        let expectRejection = CommandLine.arguments.contains("reject")
        let invalidVersion = CommandLine.arguments.contains("invalid-version")
        let connection = NSXPCConnection(machServiceName: Identity.service)
        connection.setCodeSigningRequirement(Identity.requirement(for: Identity.helper))
        connection.remoteObjectInterface = NSXPCInterface(with: EngineService.self)
        connection.activate()
        let started = ContinuousClock.now
        let proxy = connection.remoteObjectProxyWithErrorHandler { error in
            print("XPC rejected: \(error.localizedDescription)")
            exit(expectRejection ? 0 : 1)
        } as! EngineService
        proxy.snapshot(version: invalidVersion ? 999 : 1) { data, error in
            if expectRejection { print("ERROR: untrusted client reached engine"); exit(1) }
            if invalidVersion {
                guard data == nil, error != nil else { exit(1) }
                print("Unsupported protocol rejected")
            } else {
                guard let data, let snapshot = try? EngineSnapshot.decode(data), error == nil else { exit(1) }
                print("Authenticated snapshot; helper PID \(snapshot.processID); latency \(started.duration(to: .now))")
            }
            exit(0)
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { print("ERROR: probe timed out"); exit(2) }
        RunLoop.main.run()
    }
}
