import Foundation
import Security
import IrnBruInstallation
import IrnBruCore

// Only the helper supplies inventory, managed state and signed metadata. The
// read-only worker gets no installation connection or caller-selected options.
enum HomebrewUpdates {
    static func check(background: Bool = false) async throws -> Data {
        try await plan(["check"], updates: nil, background: background)
    }

    @MainActor static func plan(_ args: [String], updates: ToolUpdates?, background: Bool = false) async throws -> Data {
        let command = args.first
        let all = command == "check" ||
            (command == "upgrade" && args.dropFirst().allSatisfy { $0 == "--allow-running" })
        var frame = Data([0])
        if all || command == "upgrade" || command == "plan" {
            let cms = try await ReviewedCatalogCache.shared.snapshot(background: background)
            var length = UInt32(cms.count).bigEndian
            frame = Data([1]) + withUnsafeBytes(of: &length) { Data($0) } + cms
        }
        var query: [String: Any] = ["args": args]
        if command == "outdated" {
            guard args == ["outdated"] || args == ["outdated", "--refresh"] else {
                throw InstallError.message("Usage: bru outdated [--refresh]")
            }
            let force = args.count == 2
            if force { await ToolReleases.shared.invalidate() }
            let snapshot = await PackageSnapshotCache.shared.outdated(force: force)
            query = try outdatedQuery(snapshot, force: force)
        } else if all {
            var managed: [String: Any] = [:]
            let client = BottleInstallationClient()
            defer { client.close() }
            query["inventory"] = try JSONSerialization.jsonObject(with: await client.inventory())
            if let updates {
                for tool in ManagedPackage.allCases where tool != .jq {
                    do {
                        let data = try await updates.snapshot(tool: tool.rawValue, installedOnly: true)
                        managed[tool.rawValue] = try JSONSerialization.jsonObject(with: data)
                    } catch { managed[tool.rawValue] = error.localizedDescription }
                }
            }
            query["managed"] = managed
        } else {
            query["managed"] = [String: Any]()
        }
        let message = try JSONSerialization.data(withJSONObject: query)
        guard message.count <= 4 * 1024 * 1024 else { throw InstallError.message("Package query too large.") }
        return try await run(frame + message)
    }

    static func outdatedQuery(_ snapshot: PackageSnapshot, force: Bool) throws -> [String: Any] {
        var query: [String: Any] = [:]
        var managed: [String: Any] = [:]
        let failure = snapshot.errors["updates"]
        guard let data = snapshot.updates, let checked = snapshot.checkedAt,
              !force || failure == nil else {
            throw InstallError.message(failure ?? "No package update results available.")
        }
        query["args"] = ["outdated"]
        query["cached_updates"] = try JSONSerialization.jsonObject(with: data)
        if checked.timeIntervalSinceNow <= -3600 || failure != nil {
            query["notice"] = "Showing cached results from \(checked.formatted(date: .abbreviated, time: .shortened))."
        }
        if let failure { query["refresh_error"] = failure }
        for tool in ManagedPackage.allCases where tool != .jq {
            let key = tool.rawValue
            if let error = snapshot.errors[key] { managed[key] = error }
            else if let data = snapshot.tools[key] { managed[key] = try JSONSerialization.jsonObject(with: data) }
        }
        query["managed"] = managed
        return query
    }

    private static func run(_ message: Data) async throws -> Data {
        let client = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Library/PrivilegedHelperTools/bru-prepare")
        return try await Task.detached(priority: .userInitiated) {
            var code: SecStaticCode?, requirement: SecRequirement?
            let identity = "anchor apple generic and identifier \"dev.mxcl.irnbru.preparer\" and certificate leaf[subject.OU] = \"ZU76A67LGU\" and ! entitlement[\"com.apple.security.get-task-allow\"] exists"
            guard SecStaticCodeCreateWithPath(client as CFURL, [], &code) == errSecSuccess,
                  SecRequirementCreateWithString(identity as CFString, [], &requirement) == errSecSuccess,
                  let code, let requirement,
                  SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), requirement) == errSecSuccess else {
                throw InstallError.message("Package planner failed signature verification.")
            }
            let process = Process(), output = Pipe(), input = Pipe()
            process.executableURL = client; process.arguments = ["--package-query"]
            process.environment = ["PATH": "/usr/bin:/bin", "HOME": "/var/empty"]
            process.standardInput = input
            guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
                throw InstallError.message("Cannot open package planner channel.")
            }
            process.standardOutput = output; process.standardError = FileHandle.nullDevice
            try process.run()
            let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 70, execute: timeout)
            defer {
                timeout.cancel()
                if process.isRunning { process.terminate() }
                try? output.fileHandleForReading.close()
            }
            try input.fileHandleForWriting.write(contentsOf: message)
            try input.fileHandleForWriting.close()
            try output.fileHandleForWriting.close()
            let limit = 2 * 1024 * 1024
            var result = Data()
            while let bytes = try output.fileHandleForReading.read(upToCount: limit + 1 - result.count), !bytes.isEmpty {
                result.append(bytes)
                guard result.count <= limit else { throw InstallError.message("Package update response is too large.") }
            }
            process.waitUntilExit()
            if process.terminationReason == .uncaughtSignal {
                throw InstallError.message("Package planner stopped with signal \(process.terminationStatus). Try refreshing.")
            }
            guard process.terminationStatus == 0 else { throw InstallError.message("Package planning failed or timed out. Try again.") }
            guard let plan = try JSONSerialization.jsonObject(with: result) as? [String: Any] else {
                throw InstallError.message("Invalid package plan.")
            }
            if let failure = plan["error"] as? String { throw InstallError.message(failure) }
            return result
        }.value
    }
}
