import Foundation
import Testing
@testable import IrnBruInstallation

// Supply bru-prepare's real output to exercise sealing and activation without
// requiring a registered daemon or changing the developer's active prefix.
@Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_TERRAFORM_OUTPUT"] != nil))
func publishesPreparedTerraformAndItsCompletions() throws {
    let input = try #require(ProcessInfo.processInfo.environment["IRNBRU_TERRAFORM_OUTPUT"])
    let resolved = try #require(realpath(input, nil))
    defer { free(resolved) }
    let source = URL(fileURLWithPath: String(cString: resolved))
    let name = HashiCorpFormula.terraform.storeName
    let rack = source.appendingPathComponent("pkg/" + name)
    let receipts = try FileManager.default.contentsOfDirectory(at: rack, includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "json" }
    let receipt = try Data(contentsOf: #require(receipts.count == 1 ? receipts.first : nil))
    let plan = try BottlePlan(requested: name, manifests: [receipt])
    let parent = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
    defer { free(parent) }
    let base = URL(fileURLWithPath: String(cString: parent)).appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: base) }
    let store = try InstallationStore(base: base, owner: getuid(), catalog: .current, verify: { _ in })
    let review = try store.bottleReview(plan, job: UUID())
    _ = try store.publishBottle(plan, source: source, expectedState: review.state) { true }
    let inventory = try #require(JSONSerialization.jsonObject(with: store.bottleInventory()) as? [String: Any])
    let packages = try #require(inventory["packages"] as? [[String: Any]])
    #expect(packages.first?["source"] as? String == "hashicorp/tap")
    for file in HashiCorpFormula.terraform.files {
        #expect(FileManager.default.fileExists(atPath: base.appendingPathComponent(file).path))
    }
    let terraform = Process()
    terraform.executableURL = base.appendingPathComponent("bin/terraform")
    terraform.arguments = ["version", "-json"]
    terraform.environment = ["CHECKPOINT_DISABLE": "1", "HOME": base.path]
    let output = Pipe()
    terraform.standardOutput = output
    try terraform.run()
    terraform.waitUntilExit()
    #expect(terraform.terminationStatus == 0)
    let result = try #require(JSONSerialization.jsonObject(with: output.fileHandleForReading.readDataToEndOfFile()) as? [String: Any])
    #expect(result["terraform_version"] as? String == plan.generations.first?.identity.version)
}
