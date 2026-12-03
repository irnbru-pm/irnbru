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

private func checkPublication(_ variable: String, formulae: [TapFormula]) throws {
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
    let plan = try BottlePlan(requested: formulae.map(\.storeName).joined(separator: "\n"), manifests: receipts)
    let parent = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
    defer { free(parent) }
    let base = URL(fileURLWithPath: String(cString: parent)).appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: base) }
    let store = try InstallationStore(base: base, owner: getuid(), catalog: .current, verify: { _ in })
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
}
