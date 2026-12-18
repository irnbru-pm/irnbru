// Only for an empty disposable Tart guest. See Docs/Planning/railway-67.md.
import AppKit
import IrnBruInstallation
@testable import IrnBruHelper
@testable import IrnBruAuthorization

extension RevocationProbe {
    static func runRailwayUI() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do { try await railwayUI(); print("ALL PASSED"); exit(0) }
            catch { print("FAIL", error); exit(1) }
        }
        app.run()
    }

    static func requireGuest() throws {
        var model = [CChar](repeating: 0, count: 128)
        var size = model.count
        try check(sysctlbyname("hw.model", &model, &size, nil, 0) == 0 &&
                  model.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }.hasPrefix("VirtualMac"),
                  "Requires a disposable macOS VM")
    }

    static func installRailway() throws {
        try requireGuest()
        try check(!FileManager.default.fileExists(atPath: "/opt/bru"), "Use a fresh guest")
        let archive = try Data(contentsOf: URL(fileURLWithPath: "pkg.tgz"))
        _ = try InstallationStore(catalog: .current).publishBundle(.railway, archive: archive, replacing: nil)
    }

    static func railwayUI() async throws {
        try requireGuest()
        let store = VaultStore(service: "dev.mxcl.irnbru.railway-sessions")
        try check(try store.names().isEmpty && VaultStore().names().isEmpty, "Use an empty disposable guest")
        let gate = ToolApprovals(tool: .railway)
        try BlessingService.shared.start(authentication: gate)
        let service = OAuthService(gate, package: .railway)
        defer { service.stop(); BlessingService.shared.stop(); gate.cancelAll() }
        let key = try CloudSessionContext(profile: "default").key(for: .railway)
        try store.write(Data(#"{"token":"synthetic"}"#.utf8), account: key)
        defer { try? store.delete(key) }
        let edit = GateEdit(revision: gate.policy(for: "railway").revision, launcher: nil,
                            rule: LauncherRule(access: .noAccess, runtime: .hardened))
        try await gate.editGate(JSONEncoder().encode(edit), for: "railway")
        try service.start()
        func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap { views($0) } }
        let cases: [(String?, [String])] = [
            (nil, ["status"]), ("production", ["service", "restart"]),
            (nil, ["variables", "list"]), (nil, ["run", "env"]),
            ("staging", ["status"]), ("dev", ["status"]), ("develop", ["status"]),
            ("", ["status"]), ("unknown", ["status"]), ("PRODUCTION", ["status"]),
            ("production", ["whoami"]), (nil, ["whoami"])
        ]
        for (host, args) in cases {
            let inspectHost = args == ["whoami"]
            let client = Process(), error = Pipe()
            client.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
            client.arguments = ["-p", #"(version 1)(allow default)(deny network-outbound)(allow network-outbound (remote ip "localhost:443"))"#, "/opt/bru/bin/railway"] + args
            client.environment = host.map { ["RAILWAY_ENV": $0] } ?? [:]
            client.standardOutput = FileHandle.nullDevice
            client.standardError = error
            try client.run()
            defer { if client.isRunning { client.terminate() } }
            var seen = Set<UUID>()
            for _ in 0..<600 {
                if !client.isRunning { break }
                try await Task.sleep(for: .milliseconds(50))
                guard let id = gate.pendingSummaries.first?.id, !seen.contains(id),
                      let card = NSApp.windows.compactMap({ $0 as? ApprovalCard }).first(where: { $0.isVisible }),
                      let root = card.contentView, let deny = views(root).compactMap({ $0 as? NSButton })
                        .first(where: { $0.title == "Deny" && $0.isEnabled && !$0.isHiddenOrHasHiddenAncestor }) else { continue }
                seen.insert(id)
                if inspectHost {
                    try await gate.decide(id: id, action: "allowOnce", configuration: nil)
                } else {
                    deny.performClick(nil)
                }
            }
            try check(!client.isRunning && client.terminationStatus != 0, "Expected an offline failure")
            let message = String(decoding: error.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            print(host ?? "(unset)", args, "visible requests", seen.count)
            if inspectHost {
                try check(seen.count == 1 && message.contains("https://backboard.railway.com/graphql/v2"), "Expected production URL")
            } else if host == nil || host?.lowercased() == "production" {
                try check(seen.count == 1 && message.contains("IrnBru denied credential operation"), "Expected one denial")
            } else {
                try check(seen.isEmpty && message.contains("RAILWAY_ENV"), "Host must be rejected before review")
            }
        }
    }
}
