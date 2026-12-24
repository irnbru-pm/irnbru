import Foundation

/// Probe only command lookup, as the signed-in user. Never run Doctor or an executable found on PATH.
struct OnboardingShell: Sendable {
    let executable: String
    let home: URL
    var environment: [String: String] = ProcessInfo.processInfo.environment
    var bru = "/opt/bru/bin/bru"
    var timeout: Duration = .seconds(5)

    static var current: Self? {
        var record = passwd()
        var result: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: 16384)
        return buffer.withUnsafeMutableBufferPointer { bytes in
            guard getpwuid_r(getuid(), &record, bytes.baseAddress!, bytes.count, &result) == 0,
                  result != nil, let shell = record.pw_shell else { return nil }
            return Self(executable: String(cString: shell), home: FileManager.default.homeDirectoryForCurrentUser)
        }
    }

    enum State: Equatable {
        case checking, offer(Edit), updating, ready, fallback, failed
        var command: String? {
            switch self {
            case .ready: "bru doctor"
            case .fallback, .failed: "/opt/bru/bin/bru doctor"
            default: nil
            }
        }
    }

    private var name: String { URL(fileURLWithPath: executable).lastPathComponent }

    @concurrent func check() async -> State {
        guard FileManager.default.isExecutableFile(atPath: bru),
              let lookup = try? await lookup() else { return .fallback }
        if lookup.command == bru && !lookup.homebrewFirst { return .ready }
        guard lookup.standardConfig, lookup.command.isEmpty || lookup.command.hasPrefix("/") else { return .fallback }
        let path: String
        switch name {
        case "zsh": path = ".zshrc"
        case "bash":
            // Creating .bash_profile can hide an existing .bash_login or .profile.
            path = [".bash_profile", ".bash_login", ".profile"].first {
                var info = stat()
                return lstat(home.appendingPathComponent($0).path, &info) == 0 || errno != ENOENT
            } ?? ".bash_profile"
        case "sh", "ksh": path = ".profile"
        case "fish": path = ".config/fish/config.fish"
        default: return .fallback
        }
        let line = name == "fish" ? "set -gx PATH /opt/bru/bin $PATH" : #"export PATH="/opt/bru/bin:$PATH""#
        guard let edit = Edit(home: home, path: path, line: line, homebrewFirst: lookup.homebrewFirst) else { return .fallback }
        return .offer(edit)
    }

    private func lookup() async throws -> (command: String, standardConfig: Bool, homebrewFirst: Bool)? {
        let script: String
        switch name {
        case "zsh", "bash", "sh", "ksh":
            script = #"printf '\0bru-check\0%s\0%s\0%s\0%s\0' "$(command -v bru)" "${ZDOTDIR:-$HOME}" "$PATH" "${HOMEBREW_PREFIX:-}""#
        case "fish":
            script = #"set -l found (type -p bru | string collect); printf '\0bru-check\0%s\0%s\0%s\0%s\0' "$found" "$__fish_config_dir" (string join : $PATH) "$HOMEBREW_PREFIX""#
        default: return nil
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["-lic", script]
        process.currentDirectoryURL = home
        var env = environment
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        env["HOME"] = home.path
        env["SHELL"] = executable
        process.environment = env
        let pipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardOutput = pipe
        let reader = pipe.fileHandleForReading.fileDescriptor
        guard fcntl(reader, F_SETFL, O_NONBLOCK) == 0 else { return nil }
        try Task.checkCancellation()
        try process.run()
        defer { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        // Startup scripts may print banners, hang, or leave stdout open in a background job.
        let deadline = ContinuousClock.now + timeout
        var data = Data()
        var bytes = [UInt8](repeating: 0, count: 4096)
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            let running = process.isRunning
            let count = read(reader, &bytes, bytes.count)
            if count > 0 {
                data.append(contentsOf: bytes.prefix(count))
                if data.count > 65536 { return nil }
            } else if running {
                try await Task.sleep(for: .milliseconds(25))
            } else {
                guard process.terminationStatus == 0,
                      let marker = data.range(of: Data("\0bru-check\0".utf8), options: .backwards) else { return nil }
                let fields = data[marker.upperBound...].split(separator: 0, omittingEmptySubsequences: false)
                guard fields.count >= 5 else { return nil }
                let config = name == "fish" ? home.appendingPathComponent(".config/fish") : home
                return (String(decoding: fields[0], as: UTF8.self), String(decoding: fields[1], as: UTF8.self) == config.path,
                        homebrewFirst(path: String(decoding: fields[2], as: UTF8.self),
                                      prefix: String(decoding: fields[3], as: UTF8.self)))
            }
        }
        return nil
    }

    // Match bru doctor's ordering check. Finding bru alone says nothing about which gh runs.
    private func homebrewFirst(path: String, prefix: String) -> Bool {
        let bin = (bru as NSString).deletingLastPathComponent
        for component in path.split(separator: ":") {
            let directory = component.hasSuffix("/") ? component.dropLast() : component
            if directory == bin { return false }
            if directory == "/opt/homebrew/bin" ||
                (directory == "/usr/local/bin" && FileManager.default.fileExists(atPath: "/usr/local/bin/brew")) ||
                (!prefix.isEmpty && directory == (prefix as NSString).appendingPathComponent("bin")) {
                return true
            }
        }
        return false
    }

    struct Edit: Equatable, Sendable {
        let homebrewFirst: Bool
        let path: String
        let line: String
        private let file: URL
        private let original: Data?

        fileprivate init?(home: URL, path: String, line: String, homebrewFirst: Bool) {
            self.homebrewFirst = homebrewFirst
            self.path = path
            self.line = line
            file = home.appendingPathComponent(path)
            let fd = open(file.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
            if fd < 0 {
                guard errno == ENOENT, FileManager.default.isWritableFile(atPath: file.deletingLastPathComponent().path) else { return nil }
                original = nil
            } else {
                defer { close(fd) }
                guard let data = Self.contents(fd), let text = String(data: data, encoding: .utf8),
                      !text.contains("\0"), !text.contains(line) else { return nil }
                original = data
            }
        }

        private static func contents(_ fd: Int32) -> Data? {
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_uid == getuid(), info.st_nlink == 1, info.st_size <= 1024 * 1024 else { return nil }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
            guard let data = try? handle.read(upToCount: Int(info.st_size) + 1) ?? Data(),
                  data.count == info.st_size else { return nil }
            return data
        }

        // Recheck the approved file on the same descriptor used to append. Never replace user content.
        @concurrent func apply() async -> Bool {
            guard !Task.isCancelled else { return false }
            let flags = O_RDWR | O_APPEND | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW_ANY | O_EXLOCK
            let fd = open(file.path, flags | (original == nil ? O_CREAT | O_EXCL : 0), 0o600)
            guard fd >= 0 else { return false }
            defer { close(fd) }
            guard Self.contents(fd) == (original ?? Data()) else { return false }
            let addition = Data("\n# IrnBru\n\(line)\n".utf8)
            return addition.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) == $0.count }
        }
    }
}
