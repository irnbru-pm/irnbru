import Foundation
import Testing
@testable import IrnBruInstallation

@Test(arguments: ["--prefix=/tmp", "../foo", "npm@file:/tmp/foo", "https://example.test/x", "@scope/a/b", "npm@npm:other"])
func protectedNpmRejectsNonRegistryRequests(_ spec: String) {
    #expect(throws: (any Error).self) { try NpmPackage(spec) }
}

private func npmFixture(_ name: String, version: String, commands: [String], source: URL) throws -> BottlePlan {
    let npm = try NpmPackage(name)
    let module = "lib/node_modules/" + name
    var directories = Set(["bin", "lib", "lib/node_modules", module, module + "/bin"])
    directories.insert((module as NSString).deletingLastPathComponent)
    var entries: [[String: Any]] = directories.map { ["kind": "directory", "path": $0] }
    var files = [module + "/package.json": Data("{}".utf8)]
    var symlinks: [String: String] = [:]
    for command in commands {
        let script = module + "/bin/" + command + "-cli.js"
        symlinks["bin/" + command] = "../" + script
        files[script] = Data(version.utf8)
    }
    for (path, target) in symlinks { entries.append(["kind": "symlink", "path": path, "target": target]) }
    for (path, bytes) in files {
        entries.append(["kind": "file", "path": path, "digest": TreeManifest.hash(bytes), "size": bytes.count, "executable": path.hasSuffix(".js")])
    }
    let hash = TreeManifest.hash(Data(version.utf8))
    let identity: [String: Any] = ["recipe": "npm-global-v1", "name": npm.storeName, "version": version,
        "bottle_url": "https://registry.npmjs.org/" + name, "bottle_tag": "npm", "bottle_digest": hash,
        "metadata_digest": hash, "preparation_digest": hash, "keg_only": false, "dependencies": []]
    let encoded = try JSONSerialization.data(withJSONObject: identity, options: [.sortedKeys])
    let data = try JSONSerialization.data(withJSONObject: ["format": 1, "identity": String(decoding: encoded, as: UTF8.self), "entries": entries])
    let plan = try BottlePlan(requested: npm.storeName, manifests: [data], upgrading: version != "1")
    try plan.validateNpmRequest(npm)
    let root = source.appendingPathComponent("pkg/" + npm.storeName + "/" + TreeManifest.hash(encoded))
    let fs = FileManager.default
    for directory in directories { try fs.createDirectory(at: root.appendingPathComponent(directory), withIntermediateDirectories: true) }
    for (path, bytes) in files { try bytes.write(to: root.appendingPathComponent(path)) }
    for (path, target) in symlinks { try fs.createSymbolicLink(atPath: root.appendingPathComponent(path).path, withDestinationPath: target) }
    return plan
}

@Test(arguments: ["npm", "@scope/tool"])
func approvedNpmPublicationAndRemoval(_ name: String) throws {
    let fs = FileManager.default
    let temp = try #require(realpath(fs.temporaryDirectory.path, nil))
    defer { free(temp) }
    let scratch = URL(fileURLWithPath: String(cString: temp)).appendingPathComponent(UUID().uuidString)
    try fs.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? fs.removeItem(at: scratch) }
    let base = scratch.appendingPathComponent("store"), source = scratch.appendingPathComponent("source")
    let store = try InstallationStore(base: base, owner: getuid(), catalog: .current, verify: { _ in })
    let npm = try NpmPackage(name)
    let commands = name == "npm" ? ["npm", "npx"] : ["demo"]
    let selected = base.appendingPathComponent("opt/" + npm.storeName)
    let entry = (name == "npm" ? selected : base).appendingPathComponent("lib/node_modules/" + name + "/bin/" + commands[0] + "-cli.js")
    for version in ["1", "2"] {
        let plan = try npmFixture(name, version: version, commands: commands, source: source)
        let review = try store.bottleReview(plan, job: UUID())
        for cmd in commands { #expect(review.destinations.contains("/opt/bru/bin/" + cmd)) }
        #expect(throws: (any Error).self) { try store.publishBottle(plan, source: source, expectedState: review.state) { false } }
        if version == "1" { #expect(!fs.fileExists(atPath: selected.path)) }
        else { #expect(try String(contentsOf: entry, encoding: .utf8) == "1") }
        _ = try store.publishBottle(plan, source: source, expectedState: review.state) { true }
        #expect(try String(contentsOf: entry, encoding: .utf8) == version)
        let mode = try fs.attributesOfItem(atPath: entry.resolvingSymlinksInPath().path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o555)
        if name == "npm" { #expect(try store.publicLink("bin/npm") == nil) } // Node owns the two dispatchers.
        else { #expect(try Data(contentsOf: base.appendingPathComponent("bin/demo")) == Data(version.utf8)) }
    }
    _ = try store.uninstall(store.removalPlan([npm.storeName]), connected: { true }, isRunning: { _ in false })
    #expect(!fs.fileExists(atPath: entry.path))
    #expect(try store.publicLink("opt/" + npm.storeName) == nil)
}

@Test func npmPackageCannotPublishAnotherNpmOrNodeLauncher() throws {
    for command in ["npm", "npx", "node", "bru"] {
        #expect(throws: (any Error).self) {
            try npmFixture("unrelated", version: "1", commands: [command], source: FileManager.default.temporaryDirectory)
        }
    }
}
