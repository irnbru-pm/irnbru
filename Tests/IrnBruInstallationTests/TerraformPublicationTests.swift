import Foundation
import Testing
@testable import IrnBruInstallation

// Supply bru-prepare's real output to exercise sealing and activation without
// requiring a registered daemon or changing the developer's active prefix.
@Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_TERRAFORM_OUTPUT"] != nil))
func publishesPreparedTerraformAndItsCompletions() throws {
    try checkPublication("IRNBRU_TERRAFORM_OUTPUT", formulae: [.terraform])
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_HASHICORP_PAIR_OUTPUT"] != nil))
func publishesPackerAndTerraformLsTogether() throws {
    try checkPublication("IRNBRU_HASHICORP_PAIR_OUTPUT", formulae: [.packer, .terraformLS])
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_AWS_RUNNER_OUTPUT"] != nil))
func publishesCodeCatalystRunnerAsCcr() throws {
    try checkPublication("IRNBRU_AWS_RUNNER_OUTPUT", formulae: [.awsRunner])
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_MONGO_TOOLS_OUTPUT"] != nil))
func publishesAllMongoDatabaseTools() throws {
    try checkPublication("IRNBRU_MONGO_TOOLS_OUTPUT", formulae: [.mongoTools])
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_EC2_SELECTOR_OUTPUT"] != nil))
func publishesEc2InstanceSelector() throws {
    try checkPublication("IRNBRU_EC2_SELECTOR_OUTPUT", formulae: [.awsSelector])
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_TART_GUEST_OUTPUT"] != nil))
func publishesTartGuestAgent() throws {
    try checkPublication("IRNBRU_TART_GUEST_OUTPUT", formulae: [.tartGuest])
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_SOFTNET_OUTPUT"] != nil))
func publishesSoftnet() throws {
    try checkPublication("IRNBRU_SOFTNET_OUTPUT", formulae: [.softnet])
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_TART_GUEST_PREVIOUS"] != nil &&
                   ProcessInfo.processInfo.environment["IRNBRU_TART_GUEST_OUTPUT"] != nil))
func upgradesTartGuestAcrossTapPins() throws {
    try checkPublication("IRNBRU_TART_GUEST_OUTPUT", formulae: [.tartGuest], previous: "IRNBRU_TART_GUEST_PREVIOUS")
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_TART_OUTPUT"] != nil))
func publishesTartWithSoftnet() throws {
    try checkPublication("IRNBRU_TART_OUTPUT", formulae: [.softnet, .tart])
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_ORCHARD_OUTPUT"] != nil))
func publishesPreparedOrchard() throws {
    try checkPublication("IRNBRU_ORCHARD_OUTPUT", formulae: [.orchard])
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_TUNNEL_OUTPUT"] != nil))
func publishesPreparedTunnelClient() throws {
    try checkPublication("IRNBRU_TUNNEL_OUTPUT", formulae: [.tunnelClient])
}

private func preparedTapPlan(_ variable: String, formulae: [TapFormula], upgrading: Bool) throws -> (URL, BottlePlan) {
    let input = try #require(ProcessInfo.processInfo.environment[variable])
    let resolved = try #require(realpath(input, nil))
    defer { free(resolved) }
    let source = URL(fileURLWithPath: String(cString: resolved))
    let receipts = try formulae.map { formula in
        let rack = source.appendingPathComponent("pkg/" + formula.storeName)
        let files = try FileManager.default.contentsOfDirectory(at: rack, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        return try Data(contentsOf: #require(files.count == 1 ? files.first : nil))
    }
    return (source, try BottlePlan(requested: formulae.map(\.storeName).joined(separator: "\n"),
                                   manifests: receipts, upgrading: upgrading))
}

private func checkPublication(_ variable: String, formulae: [TapFormula], previous: String? = nil) throws {
    let (source, plan) = try preparedTapPlan(variable, formulae: formulae, upgrading: previous != nil)
    let parent = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
    defer { free(parent) }
    let base = URL(fileURLWithPath: String(cString: parent)).appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: base) }
    let store = try InstallationStore(base: base, owner: getuid(), catalog: .current, verify: { _ in })
    if let previous {
        let (oldSource, oldPlan) = try preparedTapPlan(previous, formulae: formulae, upgrading: false)
        let old = try #require(oldPlan.generations.first)
        let new = try #require(plan.generations.first)
        #expect(old.identity.bottle_tag != new.identity.bottle_tag)
        #expect(old.identity.version != new.identity.version)
        let review = try store.bottleReview(oldPlan, job: UUID())
        _ = try store.publishBottle(oldPlan, source: oldSource, expectedState: review.state) { true }
        #expect(base.appendingPathComponent("opt/" + old.identity.name).resolvingSymlinksInPath().lastPathComponent == old.identity.version)
    }
    let review = try store.bottleReview(plan, job: UUID())
    _ = try store.publishBottle(plan, source: source, expectedState: review.state) { true }
    let inventory = try #require(JSONSerialization.jsonObject(with: store.bottleInventory()) as? [String: Any])
    let packages = try #require(inventory["packages"] as? [[String: Any]])
    for formula in formulae {
        let package = try #require(packages.first { $0["name"] as? String == formula.storeName })
        #expect(package["source"] as? String == formula.tap)
        let version = try #require(package["version"] as? String)
        let keg = base.appendingPathComponent("opt/" + formula.storeName)
        for file in formula.files(version: version) where !file.hasPrefix("bin/") {
            let installed = keg.appendingPathComponent(file)
            #expect(FileManager.default.fileExists(atPath: installed.path))
            if formula == .packer || formula == .terraform {
                let text = try String(contentsOf: installed, encoding: .utf8)
                #expect(text.contains("/opt/bru/opt/" + formula.storeName + "/bin/" + formula.rawValue))
            }
        }
        for command in formula.executables.sorted() {
            let process = Process()
            process.executableURL = base.appendingPathComponent("bin/" + command)
            if formula == .tunnelClient {
                #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("libexec/cloudflared").path))
                #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("bin/cloudflared").path))
            }
            if formula == .tart || formula == .tunnelClient {
                let target = formula == .tart ? TapFormula.tartBinary : "libexec/tunnel-client"
                // Its public launcher embeds the production prefix. Check the launcher
                // here and execute the sealed binary in this disposable prefix.
                let script = try String(contentsOf: process.executableURL!, encoding: .utf8)
                #expect(script == "#!/bin/bash\nexec \"/opt/bru/opt/\(formula.storeName)/\(target)\" \"$@\"\n")
                process.executableURL = keg.appendingPathComponent(target)
            }
            process.arguments = ["--version"]
            process.environment = ["CHECKPOINT_DISABLE": "1", "HOME": base.path]
            let output = Pipe()
            process.standardOutput = output
            try process.run()
            process.waitUntilExit()
            #expect(process.terminationStatus == 0)
            let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            #expect(text.contains(version))
        }
    }
    let removal = try store.removalPlan(formulae.map(\.storeName))
    _ = try store.uninstall(removal, connected: { true }, isRunning: { _ in false })
    for formula in formulae {
        #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("opt/" + formula.storeName).path))
        for command in formula.executables {
            #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("bin/" + command).path))
        }
    }

}

// Pass separate worker transactions for releases that install the same command.
@Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_POPULAR_OUTPUTS"] != nil))
func publishesPopularTapArchivesWithCoreDependencies() throws {
    let paths = try #require(ProcessInfo.processInfo.environment["IRNBRU_POPULAR_OUTPUTS"])
    for input in paths.split(separator: ":") {
        let resolved = try #require(realpath(String(input), nil))
        defer { free(resolved) }
        let source = URL(fileURLWithPath: String(cString: resolved))
        let racks = try FileManager.default.contentsOfDirectory(at: source.appendingPathComponent("pkg"), includingPropertiesForKeys: nil)
        let taps = racks.compactMap { TapFormula(storeName: $0.lastPathComponent) }
        try #require(!taps.isEmpty)
        let receipts = try racks.map { rack in
            let files = try FileManager.default.contentsOfDirectory(at: rack, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "json" }
            return try Data(contentsOf: #require(files.count == 1 ? files.first : nil))
        }
        struct WorkerPlan: Decodable { let requested: [String] }
        let roots = try JSONDecoder().decode(WorkerPlan.self, from: Data(contentsOf: source.appendingPathComponent("plan.json"))).requested
        let plan = try BottlePlan(requested: roots.joined(separator: "\n"), manifests: receipts, upgrading: false)
        let parent = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(parent) }
        let base = URL(fileURLWithPath: String(cString: parent)).appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let store = try InstallationStore(base: base, owner: getuid(), catalog: .current, verify: { _ in })
        let review = try store.bottleReview(plan, job: UUID())
        _ = try store.publishBottle(plan, source: source, expectedState: review.state) { true }
        for formula in taps {
            for command in formula.executables {
                let publicURL = base.appendingPathComponent("bin/" + command)
                let kegURL = base.appendingPathComponent("opt/" + formula.storeName + "/bin/" + command)
                #expect(FileManager.default.isExecutableFile(atPath: publicURL.path))
                #expect(publicURL.resolvingSymlinksInPath() == kegURL.resolvingSymlinksInPath())
                if command == "applesimutils" {
                    let process = Process()
                    process.executableURL = publicURL
                    process.arguments = ["--version"]
                    let output = Pipe()
                    process.standardOutput = output
                    try process.run()
                    process.waitUntilExit()
                    #expect(process.terminationStatus == 0)
                    let version = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    #expect(version.contains("0.9.12"))
                }
            }
        }
        let removal = try store.removalPlan(taps.map(\.storeName))
        _ = try store.uninstall(removal, connected: { true }, isRunning: { _ in false })
        for command in taps.flatMap(\.executables) {
            #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("bin/" + command).path))
        }
    }
}
