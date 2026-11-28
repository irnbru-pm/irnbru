import Foundation
import Darwin
import Synchronization
import CProcessInfo
import IrnBruAuthorization

// POSIX blocking reads stay on bounded GCD workers, never Swift's cooperative
// executor. A connection owns its fd until every pending approval releases it.
final class SSHSocketPeer: Sendable {
    let fd: Int32
    let cancellation = RequestCancellation()
    init(_ fd: Int32) { self.fd = fd }
    deinit { close(fd) }
    func stop() { cancellation.cancel(); shutdown(fd, SHUT_RDWR) }
    func identity() throws -> ProcessExecution {
        try cancellation.validate()
        var raw = AVProcessIdentity()
        guard av_socket_peer_identity(fd, &raw), raw.euid == getuid() else { throw AuthorizationFailure("SSH socket peer cannot be verified.") }
        let result = try ProcessExecution.capture(raw.pid)
        guard result.version == raw.pidversion, result.started == raw.start_usec, result.session == raw.audit_session_id,
              result.session == (try ProcessExecution.capture(getpid())).session else { throw AuthorizationFailure("SSH socket execution changed.") }
        var readiness = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard poll(&readiness, 1, 0) >= 0, readiness.revents & Int16(POLLHUP | POLLERR | POLLNVAL) == 0 else {
            throw AuthorizationFailure("SSH client disconnected.")
        }
        var byte: UInt8 = 0
        let peek = recv(fd, &byte, 1, MSG_PEEK | MSG_DONTWAIT)
        guard peek != 0, peek >= 0 || errno == EAGAIN || errno == EWOULDBLOCK else { throw AuthorizationFailure("SSH client disconnected.") }
        return result
    }
    func send(_ response: Data) throws {
        try cancellation.validate()
        var count = UInt32(response.count).bigEndian
        var frame = withUnsafeBytes(of: &count) { Data($0) }; frame.append(response)
        let sent = frame.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, $0.count, MSG_DONTWAIT) }
        guard sent == frame.count else { stop(); throw AuthorizationFailure("SSH client could not receive the response.") }
    }
    func read(_ count: Int) -> Data? {
        var result = Data(count: count)
        let okay = result.withUnsafeMutableBytes { bytes in
            var offset = 0
            while offset < count {
                let n = recv(fd, bytes.baseAddress!.advanced(by: offset), count - offset, 0)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { return false }
                offset += n
            }
            return true
        }
        return okay ? result : nil
    }
}

final class SSHSocket: Sendable {
    typealias Handler = @Sendable (SSHSocketPeer, Data, @escaping @Sendable () -> Void) -> Void
    private let clients = Mutex<[UUID: SSHSocketPeer]>([:])
    private let state = Mutex<(source: (any DispatchSourceRead)?, lock: Int32)>((nil, -1))
    let path: String
    init(path: String) { self.path = path }
    func start(handler: @escaping Handler) throws {
        guard path.utf8.count < 104, av_original_parent_tracking_available() else { throw AuthorizationFailure("SSH Agent requires original process ancestry support and a valid socket path.") }
        let parent = URL(fileURLWithPath: path).deletingLastPathComponent().path
        try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var metadata = stat()
        guard lstat(parent, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFDIR, metadata.st_uid == getuid(), metadata.st_mode & 0o077 == 0 else { throw AuthorizationFailure("SSH socket directory must be private and owned by you.") }
        let lock = open(parent + "/lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw AuthorizationFailure("Could not lock SSH socket directory.") }
        var installed = false
        defer { if !installed { close(lock) } }
        guard fstat(lock, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG, metadata.st_uid == getuid(), metadata.st_mode & 0o077 == 0,
              flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw AuthorizationFailure("SSH agent is already running or its lock is unsafe.") }
        if lstat(path, &metadata) == 0 {
            guard metadata.st_mode & S_IFMT == S_IFSOCK, metadata.st_uid == getuid() else { throw AuthorizationFailure("Refusing to replace an unrelated SSH socket path.") }
            guard unlink(path) == 0 else { throw AuthorizationFailure("Cannot remove the previous SSH socket.") }
        } else if errno != ENOENT { throw AuthorizationFailure("Cannot inspect SSH socket path.") }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw AuthorizationFailure("Cannot create SSH agent socket.") }
        defer { if !installed { close(fd) } }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var address = sockaddr_un(); address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutablePointer(to: &address.sun_path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: 104) { out in path.withCString { _ = strcpy(out, $0) } }
        }
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 16) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw AuthorizationFailure("Could not listen on SSH agent socket.") }
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .global(qos: .userInitiated))
        source.setEventHandler { [weak self] in
            guard let self else { return }
            while true {
                let accepted = accept(fd, nil, nil)
                guard accepted >= 0 else { break }
                _ = fcntl(accepted, F_SETFL, 0); _ = fcntl(accepted, F_SETFD, FD_CLOEXEC)
                var timeout = timeval(tv_sec: 120, tv_usec: 0), yes: Int32 = 1
                setsockopt(accepted, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
                setsockopt(accepted, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
                let peer = SSHSocketPeer(accepted), id = UUID()
                let admitted = self.clients.withLock { clients in
                    guard clients.count < 16 else { return false }
                    clients[id] = peer; return true
                }
                guard admitted else { peer.stop(); continue }
                DispatchQueue.global(qos: .userInitiated).async { [self] in
                    defer { peer.stop(); clients.withLock { _ = $0.removeValue(forKey: id) } }
                    while let size = peer.read(4) {
                        let length = size.reduce(0) { ($0 << 8) | Int($1) }
                        guard length > 0, length <= 256 * 1024, let packet = peer.read(length) else { break }
                        let completion = DispatchSemaphore(value: 0)
                        handler(peer, packet) { completion.signal() }
                        // A live client can wait for review across Spaces or screen locks.
                        while completion.wait(timeout: .now() + 5) == .timedOut {
                            guard (try? peer.identity()) != nil else { return }
                        }
                        guard (try? peer.cancellation.validate()) != nil else { break }
                    }
                }
            }
        }
        source.setCancelHandler { close(fd); close(lock) }
        state.withLock { $0 = (source, lock) }; installed = true; source.resume()
    }
    func stop() {
        state.withLock { value in value.source?.cancel(); value = (nil, -1) }
        clients.withLock { clients in for peer in clients.values { peer.stop() } }
    }
    deinit { stop() }
}
