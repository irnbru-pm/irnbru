import Foundation
import AV5Core
import Synchronization

final class Session: NSObject, EngineService, Sendable {
    let engine: Engine
    init(engine: Engine) { self.engine = engine }

    func snapshot(version: Int, reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task {
            do { reply(try await engine.snapshot(version: version), nil) }
            catch { reply(nil, "Unsupported engine protocol.") }
        }
    }
    func setLoginEnabled(_ enabled: Bool, version: Int, reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task {
            do { reply(try await engine.setLoginEnabled(enabled, version: version), nil) }
            catch { reply(nil, "Could not change login startup: \(error.localizedDescription)") }
        }
    }
}

// NSXPCConnection supports concurrent sends and invalidation. The registry itself
// is locked; this wrapper carries only that Foundation thread-safe reference.
private struct Peer: @unchecked Sendable { let connection: NSXPCConnection }

final class Server: NSObject, NSXPCListenerDelegate, Sendable {
    let engine: Engine
    private let connections = Mutex<[ObjectIdentifier: Peer]>([:])
    init(engine: Engine) { self.engine = engine }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard connection.effectiveUserIdentifier == getuid() else { return false }
        connection.setCodeSigningRequirement(Identity.requirement(for: Identity.app))
        connection.exportedInterface = NSXPCInterface(with: EngineService.self)
        connection.exportedObject = Session(engine: engine)
        connection.remoteObjectInterface = NSXPCInterface(with: AppEvents.self)
        let key = ObjectIdentifier(connection)
        connection.invalidationHandler = { [weak self] in
            self?.connections.withLock { _ = $0.removeValue(forKey: key) }
        }
        connections.withLock { $0[key] = Peer(connection: connection) }
        connection.activate()
        return true
    }

    func notifyQuit(completion: @escaping @Sendable () -> Void) {
        let peers = connections.withLock { Array($0.values) }
        let group = DispatchGroup()
        for peer in peers {
            group.enter()
            let finished = Mutex(false)
            let finish: @Sendable () -> Void = {
                let first = finished.withLock { value in
                    guard !value else { return false }
                    value = true
                    return true
                }
                if first { group.leave() }
            }
            guard let proxy = peer.connection.remoteObjectProxyWithErrorHandler({ _ in finish() }) as? AppEvents else {
                finish()
                continue
            }
            proxy.helperWillQuit(reply: finish)
        }
        group.notify(queue: .main, execute: completion)
    }
}
