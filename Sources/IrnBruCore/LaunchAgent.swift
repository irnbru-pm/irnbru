import Foundation

public struct LaunchAgent: Sendable {
    public let appURL: URL
    public init(appURL: URL) { self.appURL = appURL }

    public var helperURL: URL {
        appURL.appendingPathComponent("Contents/Library/LoginItems/IrnBru Helper.app/Contents/MacOS/IrnBruHelper")
    }
    private var supportURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/\(Identity.app)")
    }
    public var loginURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/\(Identity.service).plist")
    }
    public var plist: Data {
        get throws {
            try PropertyListSerialization.data(fromPropertyList: [
                "Label": Identity.service,
                "AssociatedBundleIdentifiers": Identity.app,
                "ProgramArguments": [helperURL.path],
                "MachServices": [PackageIdentity.service: true, Identity.service: true, "dev.mxcl.irnbru.approval": true, "dev.mxcl.irnbru.az-approval": true, "dev.mxcl.irnbru.doctl-approval": true, "dev.mxcl.irnbru.vercel-approval": true, "dev.mxcl.irnbru.firebase-approval": true, "dev.mxcl.irnbru.hog-approval": true, "dev.mxcl.irnbru.supabase-approval": true, "dev.mxcl.irnbru.keyring-approval": true, "dev.mxcl.irnbru.railway-approval": true, "dev.mxcl.irnbru.fly-approval": true, "dev.mxcl.irnbru.cf-approval": true, "dev.mxcl.irnbru.gcloud-approval": true, "dev.mxcl.irnbru.aws": true, "dev.mxcl.irnbru.gpg": true, "dev.mxcl.irnbru.scripts": true],
                "RunAtLoad": true,
                "ProcessType": "Interactive",
            ], format: .xml, options: 0)
        }
    }

    public var loginEnabled: Bool { FileManager.default.fileExists(atPath: loginURL.path) }

    static func desiredLogin(explicit: Bool?, registered: Bool, installerVerified: Bool) -> Bool {
        explicit ?? (registered || installerVerified)
    }

    public func reconcileLogin(installerVerified: Bool) throws {
        // Only the menu helper writes the explicit preference. Automatic setup
        // must never turn a default into an explicit choice.
        let explicit = UserDefaults.standard.persistentDomain(forName: Identity.helper)?["startAtLogin"] as? Bool
        let enabled = Self.desiredLogin(explicit: explicit, registered: loginEnabled, installerVerified: installerVerified)
        if enabled != loginEnabled { try setLoginEnabled(enabled) }
    }

    public func setLoginEnabled(_ enabled: Bool) throws {
        if enabled {
            try FileManager.default.createDirectory(at: loginURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try plist.write(to: loginURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: loginURL.path)
        } else if FileManager.default.fileExists(atPath: loginURL.path) {
            try FileManager.default.removeItem(at: loginURL)
        }
    }

    // launchctl is deliberately confined to this app's user-domain service.
    @concurrent public func start(recover: Bool = false) async throws {
        let target = "gui/\(getuid())/\(Identity.service)"
        if try run(["print", target]) == 0 {
            if recover, try run(["kickstart", "-k", target]) != 0 {
                throw CocoaError(.executableRuntimeMismatch)
            }
            return
        }
        try FileManager.default.createDirectory(at: supportURL, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        let transient = supportURL.appendingPathComponent("LaunchAgent.plist")
        try plist.write(to: transient, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: transient.path)
        guard try run(["bootstrap", "gui/\(getuid())", transient.path]) == 0 else {
            throw CocoaError(.executableLoad)
        }
    }

    @concurrent public func stop() async throws {
        let target = "gui/\(getuid())/\(Identity.service)"
        if try run(["print", target]) == 0, try run(["bootout", target]) != 0 {
            throw CocoaError(.executableRuntimeMismatch)
        }
    }

    @concurrent public func stopPredecessor() async throws {
        let target = "gui/\(getuid())/com.automicvault.av5.engine"
        if try run(["print", target]) == 0, try run(["bootout", target]) != 0 {
            throw CocoaError(.executableRuntimeMismatch)
        }
    }

    private func run(_ arguments: [String]) throws -> Int32 {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        task.arguments = arguments
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try task.run()
        task.waitUntilExit()
        return task.terminationStatus
    }
}
