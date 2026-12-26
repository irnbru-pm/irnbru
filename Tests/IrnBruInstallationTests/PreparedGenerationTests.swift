import Foundation
import Darwin
import Testing
@testable import IrnBruInstallation

private let preparedBytes = Data("complete file".utf8)
private func preparedData(_ change: (inout [[String: Any]]) -> Void = { _ in }) throws -> Data {
    let digest = String(repeating: "a", count: 64)
    let identity = try JSONSerialization.data(withJSONObject: [
        "recipe": "full-bottle-v2", "name": "fixture", "version": "1.2_3", "bottle_tag": "arm64_tahoe",
        "bottle_digest": digest, "bottle_url": "https://ghcr.io/v2/homebrew/core/fixture/blobs/sha256:" + digest,
        "metadata_digest": digest, "dependencies": []
    ], options: [.sortedKeys])
    var entries: [[String: Any]] = [
        ["path": "bin", "kind": "directory"],
        ["path": "bin/tool", "kind": "file", "digest": TreeManifest.hash(preparedBytes), "size": preparedBytes.count, "executable": true],
        ["path": "bin/alias", "kind": "symlink", "target": "tool"],
        ["path": "share", "kind": "directory"],
        ["path": "share/manual", "kind": "file", "digest": TreeManifest.hash(preparedBytes), "size": preparedBytes.count, "executable": false]
    ]
    change(&entries)
    return try JSONSerialization.data(withJSONObject: ["format": 1, "identity": String(decoding: identity, as: UTF8.self), "entries": entries])
}

@Test func preparedManifestAcceptsLargeExecutablesUpToTheFileLimit() throws {
    let limit = 64 << 30
    _ = try PreparedGeneration.decode(preparedData { $0[1]["size"] = limit })
    let oversized = try preparedData { $0[1]["size"] = limit + 1 }
    #expect(throws: (any Error).self) { try PreparedGeneration.decode(oversized) }
}

@Test func publicationAcceptsFiveGiBOfPreparedFiles() throws {
    let manifest = try preparedData { entries in
        for index in 0..<5 {
            var file = entries[1]
            file["path"] = "share/payload-\(index)"
            file["size"] = 1 << 30
            entries.append(file)
        }
    }
    _ = try BottlePlan(requested: "fixture", manifests: [manifest])
}

@Test func preparedManifestBindsIdentityAndFullTree() throws {
    let value = try PreparedGeneration.decode(preparedData())
    #expect(try value.descriptor().version == "1.2_3")
    #expect(value.generation == TreeManifest.hash(Data(value.identity.utf8)))
    #expect(value.entries.count == 5)
}

@Test func caPreparationBindsTrustSnapshotAndRejectsUnknownRecipes() throws {
    var data = try #require(JSONSerialization.jsonObject(with: preparedData()) as? [String: Any])
    let raw = try #require(data["identity"] as? String)
    var identity = try #require(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
    identity["recipe"] = "full-bottle-v3"
    identity["name"] = "ca-certificates"
    identity["preparation_digest"] = TreeManifest.hash(preparedBytes)
    var entries = try #require(data["entries"] as? [[String: Any]])
    entries += [["path": "runtime", "kind": "directory"],
                ["path": "runtime/cert.pem", "kind": "file", "digest": TreeManifest.hash(preparedBytes), "size": preparedBytes.count, "executable": false]]
    data["entries"] = entries
    func encoded() throws -> Data {
        data["identity"] = String(decoding: try JSONSerialization.data(withJSONObject: identity, options: [.sortedKeys]), as: UTF8.self)
        return try JSONSerialization.data(withJSONObject: data)
    }
    let first = try PreparedGeneration.decode(encoded())
    identity["preparation_digest"] = String(repeating: "b", count: 64)
    #expect(throws: (any Error).self) { try PreparedGeneration.decode(encoded()) }
    entries[entries.count-1]["digest"] = String(repeating: "b", count: 64)
    data["entries"] = entries
    #expect(try PreparedGeneration.decode(encoded()).generation != first.generation)
    identity["name"] = "unreviewed"
    #expect(throws: (any Error).self) { try PreparedGeneration.decode(encoded()) }
}
@Test(arguments: ["../../outside", "/etc/passwd", "alias", "missing", "../bin/alias/../tool"])
func preparedManifestRejectsEscapesCyclesAndDanglingLinks(_ target: String) throws {
    let data = try preparedData { $0[2]["target"] = target }
    #expect(throws: (any Error).self) { try PreparedGeneration.decode(data) }
}
@Test func preparedManifestRejectsAliasesAndFilesBelowLinks() throws {
    for path in ["../bad", "/absolute", "bin/TOOL", "bin/alias/child", ".irnbru-receipt.json", ".IRNBRU-RECEIPT.JSON"] {
        let data = try preparedData { entries in var file = entries[1]; file["path"] = path; entries.append(file) }
        #expect(throws: (any Error).self) { try PreparedGeneration.decode(data) }
    }
}
private func generationFixture(_ action: (URL, InstallationStore, URL, Data) throws -> Void) throws {
    let pointer = try #require(realpath(FileManager.default.temporaryDirectory.path, nil)); defer { free(pointer) }
    let root = URL(fileURLWithPath: String(cString: pointer)).appendingPathComponent("generation-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("source")
    for folder in ["bin", "share"] { try FileManager.default.createDirectory(at: source.appendingPathComponent(folder), withIntermediateDirectories: true) }
    for path in ["bin/tool", "share/manual"] { try preparedBytes.write(to: source.appendingPathComponent(path)) }
    try FileManager.default.createSymbolicLink(atPath: source.appendingPathComponent("bin/alias").path, withDestinationPath: "tool")
    let store = try InstallationStore(base: root.appendingPathComponent("store"), owner: getuid(), catalog: .current, verify: { _ in })
    try action(root, store, source, preparedData())
}
@Test func sealsCompleteGenerationWithoutActivatingCommands() throws {
    try generationFixture { root, store, source, data in
        let result = try store.sealPreparedGeneration(source: source, manifest: data).directory
        #expect(try Data(contentsOf: result.appendingPathComponent("share/manual")) == preparedBytes)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: result.appendingPathComponent("bin/alias").path) == "tool")
        #expect((try FileManager.default.attributesOfItem(atPath: result.appendingPathComponent("bin/tool").path)[.posixPermissions] as? NSNumber)?.intValue == 0o555)
        #expect((try FileManager.default.attributesOfItem(atPath: result.appendingPathComponent("share/manual").path)[.posixPermissions] as? NSNumber)?.intValue == 0o444)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("store/bin/tool").path))
        #expect(try store.sealPreparedGeneration(source: source, manifest: data).directory == result)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: result.appendingPathComponent("bin/tool").path)
        #expect(throws: (any Error).self) { try store.sealPreparedGeneration(source: source, manifest: data) }
    }
}
@Test func generationChecksSiblingsAcrossDistinctParentsAndVerificationPasses() throws {
    try generationFixture { _, store, source, _ in
        let paths = ["bin/sub/a", "bin/sub/b", "share/sub/a", "share/sub/b"]
        let data = try preparedData { entries in
            for folder in ["bin/sub", "share/sub"] {
                entries.append(["path": folder, "kind": "directory"])
            }
            for path in paths {
                let bytes = Data(path.utf8)
                entries.append(["path": path, "kind": "file", "digest": TreeManifest.hash(bytes),
                                "size": bytes.count, "executable": false])
            }
        }
        for path in paths {
            let file = source.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(path.utf8).write(to: file)
        }
        let result = try store.sealPreparedGeneration(source: source, manifest: data).directory
        #expect(try store.sealPreparedGeneration(source: source, manifest: data).directory == result)
        let last = result.appendingPathComponent("share/sub/b")
        try FileManager.default.removeItem(at: last)
        try Data("share/sub/a".utf8).write(to: last)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: last.path)
        #expect(throws: (any Error).self) { try store.sealPreparedGeneration(source: source, manifest: data) }
    }
}

@Test func generationSealingChecksTheLastChunkBeforePublishing() throws {
    try generationFixture { _, store, source, _ in
        let file = source.appendingPathComponent("bin/tool")
        var payload = Data(repeating: 42, count: 1024 * 1024 + 1)
        let receipt = try preparedData { entries in
            entries[1]["size"] = payload.count
            entries[1]["digest"] = TreeManifest.hash(payload)
        }
        payload[payload.count - 1] = 0
        try payload.write(to: file)
        #expect(throws: (any Error).self) { try store.sealPreparedGeneration(source: source, manifest: receipt) }
        payload[payload.count - 1] = 42
        try payload.write(to: file)
        let sealed = try store.sealPreparedGeneration(source: source, manifest: receipt)
        #expect(try Data(contentsOf: sealed.directory.appendingPathComponent("bin/tool")) == payload)
    }
}

@Test func sealAndVerifyExplicitOwnerWrite() throws {
    try generationFixture { _, store, source, _ in
        let receipt = try preparedData { entries in
            entries[1]["owner_writable"] = true
            entries[4]["owner_writable"] = true
        }
        let result = try store.sealPreparedGeneration(source: source, manifest: receipt).directory
        for (path, mode) in [("bin/tool", 0o755), ("share/manual", 0o644)] {
            let attributes = try FileManager.default.attributesOfItem(atPath: result.appendingPathComponent(path).path)
            #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == mode)
        }
        #expect(try store.sealPreparedGeneration(source: source, manifest: receipt).directory == result)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: result.appendingPathComponent("share/manual").path)
        #expect(throws: (any Error).self) { try store.sealPreparedGeneration(source: source, manifest: receipt) }
    }
}

@Test func generationSubstitutionDoesNotPublishAndRetryWorks() throws {
    try generationFixture { root, store, source, data in
        try Data("wrong".utf8).write(to: source.appendingPathComponent("bin/tool"))
        #expect(throws: (any Error).self) { try store.sealPreparedGeneration(source: source, manifest: data) }
        let generation = try PreparedGeneration.decode(data).generation
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("store/pkg/fixture/\(generation)").path))
        try preparedBytes.write(to: source.appendingPathComponent("bin/tool"))
        _ = try store.sealPreparedGeneration(source: source, manifest: data)
    }
}
@Test func generationRefusesSourceSymlinkSubstitution() throws {
    try generationFixture { _, store, source, data in
        let file = source.appendingPathComponent("bin/tool")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(atPath: file.path, withDestinationPath: "../share/manual")
        #expect(throws: (any Error).self) { try store.sealPreparedGeneration(source: source, manifest: data) }
    }
}
@Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_PREPARED_TEST_ROOT"] != nil))
func sealsRustPreparedBottleArtifacts() throws {
    let input = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["IRNBRU_PREPARED_TEST_ROOT"]))
    try generationFixture { root, store, _, _ in
        let metadata = try JSONSerialization.jsonObject(with: Data(contentsOf: input.appendingPathComponent("plan.json"))) as! [String: Any]
        let directories = try #require(metadata["generations"] as? [String: String])
        let manifests = directories.map { input.appendingPathComponent("pkg/\($0.key)/\($0.value).json") }
        #expect(!manifests.isEmpty)
        let requested = try #require(metadata["requested"] as? [String]).joined(separator: "\n")
        let receipts = try manifests.map { url in
            let bytes = try Data(contentsOf: url)
            do { _ = try PreparedGeneration.decode(bytes) }
            catch { throw InstallError.message("Invalid receipt at \(url.path): \(error)") }
            return bytes
        }
        let plan = try BottlePlan(requested: requested, manifests: receipts)
        if let path = ProcessInfo.processInfo.environment["IRNBRU_RESOLVED_TEST_PLAN"] {
            let resolution = try ResolvedBottlePlan(data: Data(contentsOf: URL(fileURLWithPath: path)))
            try resolution.validate(plan)
        }
        #expect(!(try plan.review(job: UUID(), state: "fixture")).destinations.isEmpty)
        for path in manifests {
            let data = try Data(contentsOf: path)
            let decoded = try PreparedGeneration.decode(data)
            #expect(try decoded.directory == path.deletingPathExtension().lastPathComponent)
            let result = try store.sealPreparedGeneration(source: path.deletingPathExtension(), manifest: data)
            #expect(try store.sealPreparedGeneration(source: path.deletingPathExtension(), manifest: data) == result)
        }
        let job = UUID(), connection = UUID()
        let review = try store.bottleReview(plan, job: job)
        var approval = BottleApproval(review: review, connection: connection)
        try approval.consume(job: job.uuidString, digest: review.digest, connection: connection, connected: true)
        _ = try store.publishBottle(plan, source: input, expectedState: review.state) { true }
        if requested.hasPrefix("formula.") {
            let prefix = root.appendingPathComponent("store")
            for (path, target) in plan.links where target.contains("pkg/" + requested + "/") {
                let link = prefix.appendingPathComponent(path)
                #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == target)
                #expect(FileManager.default.fileExists(atPath: link.path))
            }
        }
        if let copy = ProcessInfo.processInfo.environment["IRNBRU_PUBLISHED_TEST_COPY"] {
            try FileManager.default.copyItem(at: root.appendingPathComponent("store"), to: URL(fileURLWithPath: copy))
        }
        if requested.hasPrefix("rustup.") {
            let bin = root.appendingPathComponent("store/opt/" + requested + "/bin")
            let project = root.appendingPathComponent("project")
            try FileManager.default.createDirectory(at: project.appendingPathComponent("src"), withIntermediateDirectories: true)
            try Data("[package]\nname='probe'\nversion='0.1.0'\nedition='2021'\n".utf8)
                .write(to: project.appendingPathComponent("Cargo.toml"))
            try Data("/// ```\n/// assert_eq!(probe::answer(), 42);\n/// ```\npub fn answer() -> u8 { 42 }".utf8)
                .write(to: project.appendingPathComponent("src/lib.rs"))
            let process = Process()
            process.executableURL = bin.appendingPathComponent("cargo")
            process.currentDirectoryURL = project
            process.arguments = ["test", "--offline"]
            process.environment = ["HOME": root.path, "CARGO_HOME": root.appendingPathComponent("cargo").path,
                                   "PATH": bin.path + ":/usr/bin:/bin", "RUSTC": bin.appendingPathComponent("rustc").path,
                                   "RUSTDOC": bin.appendingPathComponent("rustdoc").path]
            try process.run()
            process.waitUntilExit()
            #expect(process.terminationStatus == 0)
        }
        for (path, target) in plan.aliases {
            let alias = root.appendingPathComponent("store/" + path)
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: alias.path) == target)
            #expect(FileManager.default.fileExists(atPath: alias.path))
        }
        var expectedLinks = plan.links
        let installed = Set(plan.generations.map(\.identity.name))
        for family in CommandFamily.allCases {
            let winner = family.winner(installed: installed, explicit: Set(plan.requestedNames))
            expectedLinks.merge(family.targets(winner)) { _, selected in selected }
        }
        for (path, target) in expectedLinks {
            let published = root.appendingPathComponent("store").appendingPathComponent(path)
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: published.path) == target)
        }
    }
}

@Test func runtimeLayoutRecipeIsRestrictedToNodeAndOpenSSL() throws {
    var data = try #require(JSONSerialization.jsonObject(with: preparedData()) as? [String: Any])
    let raw = try #require(data["identity"] as? String)
    var identity = try #require(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
    identity["recipe"] = "full-bottle-v4"
    for name in ["node", "openssl@4", "ca-certificates", "unknown"] {
        identity["name"] = name
        data["identity"] = String(decoding: try JSONSerialization.data(withJSONObject: identity), as: UTF8.self)
        let bytes = try JSONSerialization.data(withJSONObject: data)
        if ["node", "openssl@4"].contains(name) { _ = try PreparedGeneration.decode(bytes) }
        else { #expect(throws: (any Error).self) { try PreparedGeneration.decode(bytes) } }
    }
}

@Test func tapStateIsPrivateAndNeverRepopulatedThroughUserLinks() throws {
    let name = "formula.vendor.tools.widget", tag = "commit-" + String(repeating: "a", count: 40)
    let url = "https://example.com/widget.zip", digest = String(repeating: "b", count: 64)
    let notices = ["Run vendor/tools/widget from \(tag) in a file-only sandbox.",
                   "Download \(url). Review the staged files and public destinations before publication."]
    let identity = PreparedGeneration.Identity(recipe: "homebrew-formula-v1", name: name, version: "1.0",
        bottle_url: url, bottle_digest: digest, bottle_tag: tag, metadata_digest: digest, dependencies: [],
        preparation_digest: digest, preparation_notices: notices, keg_only: false)
    var entries = ["var", "var/" + name, "var/" + name + "/widget", "var/" + name + "/widget/builds", "bin"].map {
        PreparedGeneration.Entry(path: $0, kind: "directory", digest: nil, size: nil, executable: nil, target: nil)
    }
    entries.append(.init(path: "bin/widget", kind: "file", digest: digest, size: 8, executable: true, target: nil))
    let manifest = PreparedGeneration(format: 1, identity: String(decoding: try JSONEncoder().encode(identity), as: UTF8.self), entries: entries)
    let plan = try BottlePlan(requested: name, manifests: [JSONEncoder().encode(manifest)])
    try generationFixture { root, store, _, _ in
        let fm = FileManager.default
        let state = root.appendingPathComponent("store/var/" + name)
        let widget = state.appendingPathComponent("widget")
        try store.installTapState(plan, user: getuid(), publish: false)
        #expect(!fm.fileExists(atPath: state.path))
        try store.installTapState(plan, user: getuid(), publish: true)
        #expect(fm.isWritableFile(atPath: widget.appendingPathComponent("builds").path))
        #expect((try fm.attributesOfItem(atPath: state.path)[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        try fm.removeItem(at: widget)
        try fm.createSymbolicLink(at: widget, withDestinationURL: root)
        try store.installTapState(plan, user: getuid(), publish: true)
        #expect(!fm.fileExists(atPath: root.appendingPathComponent("builds").path))
        try fm.removeItem(at: state)
        try fm.createSymbolicLink(at: state, withDestinationURL: root)
        #expect(throws: (any Error).self) { try store.installTapState(plan, user: getuid(), publish: false) }
    }
}

@Test func sandboxedFormulaPublicationBindsTheCommandAndCompletionPaths() throws {
    let formula = try #require(SandboxedFormula("formula.example.tools.widget"))
    func entry(_ path: String, _ kind: String = "file", executable: Bool = false) -> PreparedGeneration.Entry {
        .init(path: path, kind: kind, digest: nil, size: 16, executable: executable, target: nil)
    }
    let namespace = "formula.example.tools.widget"
    #expect(formula.valid(entries: [entry("etc/\(namespace)/hooks/bootstrap.sh", executable: true),
                                    entry("var/\(namespace)/builds", "directory")]))
    #expect(!formula.valid(entries: [entry("etc/\(namespace)/config", "symlink")]))
    #expect(!formula.valid(entries: [entry("etc/\(namespace)-other/config")]))
    #expect(!formula.valid(entries: [entry("var/\(namespace)/seed")]))
    #expect(!formula.valid(entries: [entry("var/another", "directory")]))
    let binary = entry("bin/widget", executable: true)
    let completion = entry("etc/bash_completion.d/widget")
    #expect(formula.valid(entries: [binary, completion]))
    let companion = entry("bin/widget-helper", executable: true)
    #expect(formula.valid(entries: [binary, companion, completion]))
    #expect(formula.commandPaths(in: [companion, completion, binary]) == ["bin/widget", "bin/widget-helper"])
    #expect(formula.valid(entries: [companion]))
    let admin = entry("sbin/WidgetAdmin", executable: true)
    #expect(formula.commandPaths(in: [admin, binary]) == ["bin/widget", "sbin/WidgetAdmin"])
    #expect(formula.valid(entries: [admin]))
    let alias = entry("bin/alias", executable: true)
    #expect(formula.valid(entries: [alias, entry("etc/bash_completion.d/alias")]))
    #expect(!formula.valid(entries: [alias, completion]))
    let binData = entry("bin/widget-helper")
    #expect(formula.valid(entries: [binary, binData]))
    #expect(formula.commandPaths(in: [binary, binData]) == ["bin/widget"])
    for directory in ["etc/bash_completion.d", "share/bash-completion/completions"] {
        let path = directory + "/widget.bash"
        #expect(formula.valid(entries: [binary, entry(path)]))
        #expect(!formula.valid(entries: [binary, entry(path, executable: true)]))
        #expect(!formula.valid(entries: [binary, entry(path, "symlink")]))
        #expect(!formula.valid(entries: [binary, binData, entry(directory + "/widget-helper.bash")]))
    }
    #expect(formula.valid(entries: [binary] + (0..<20).map { entry("bin/tool-\($0)", executable: true) }))
    #expect(formula.valid(entries: [entry("share/man/man5/widget.5"), entry("share/doc/widget/guide.html")]))
    #expect(formula.valid(entries: [entry("include/widget.h"), entry("lib/libwidget.dylib")]))
    #expect(formula.valid(entries: [binary, entry("libexec/resources/nested/table.dat")]))
    #expect(!formula.valid(entries: [entry("share/fish/vendor_conf.d/startup.fish")]))
    #expect(!formula.valid(entries: [entry("etc.example/profile")]))
    for extra in [entry("etc/profile"),
                  entry("etc/bash_completion.d/widget", executable: true), entry("share/zsh/site-functions/_widget", "symlink")] {
        #expect(!formula.valid(entries: [binary, extra]))
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_GENERIC_TAR_OUTPUT"] != nil))
func publishesGenericTarReleasesAndRunsTheirPublicCommands() throws {
    let source = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["IRNBRU_GENERIC_TAR_OUTPUT"]))
    let names = ["formula.norwoodj.tap.helm-docs", "formula.openclaw.tap.goplaces", "formula.steipete.tap.gifgrep"]
    let data = try names.map { name in
        let rack = source.appendingPathComponent("pkg/" + name)
        let files = try FileManager.default.contentsOfDirectory(at: rack, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        return try Data(contentsOf: #require(files.count == 1 ? files.first : nil))
    }
    let plan = try BottlePlan(requested: names.joined(separator: "\n"), manifests: data)
    try generationFixture { root, store, _, _ in
        let review = try store.bottleReview(plan, job: UUID())
        _ = try store.publishBottle(plan, source: source, expectedState: review.state) { true }
        for generation in plan.generations {
            let identity = generation.identity
            #expect(identity.recipe == "homebrew-formula-v1")
            let formula = try #require(SandboxedFormula(identity.name))
            let process = Process()
            process.executableURL = root.appendingPathComponent("store/bin/" + formula.name)
            process.arguments = ["--version"]
            process.environment = ["HOME": root.path]
            let output = Pipe()
            process.standardOutput = output
            process.standardError = output
            try process.run()
            let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            #expect(process.terminationStatus == 0 && text.contains(identity.version))
        }
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_MYSQL_TEST_ROOT"] != nil && ProcessInfo.processInfo.environment["IRNBRU_MARIADB_TEST_ROOT"] != nil))
func mariadbPublicationPreservesExistingMySQLConfigurationAndData() throws {
    try generationFixture { root, store, _, _ in
        func publish(_ name: String, input: String) throws {
            let source = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment[input]))
            let metadata = try JSONSerialization.jsonObject(with: Data(contentsOf: source.appendingPathComponent("plan.json")))
            let directories = try #require((metadata as? [String: Any])?["generations"] as? [String: String])
            let receipts = try directories.map { try Data(contentsOf: source.appendingPathComponent("pkg/\($0.key)/\($0.value).json")) }
            let plan = try BottlePlan(requested: name, manifests: receipts)
            let review = try store.bottleReview(plan, job: UUID())
            _ = try store.publishBottle(plan, source: source, expectedState: review.state) { true }
        }
        let prefix = root.appendingPathComponent("store")
        let active = prefix.appendingPathComponent("etc/my.cnf")
        let data = prefix.appendingPathComponent("var/mysql")
        try publish("mysql", input: "IRNBRU_MYSQL_TEST_ROOT")
        #expect(!FileManager.default.fileExists(atPath: data.path))
        let custom = try Data(contentsOf: active) + Data("\nmax_connections = 25\n".utf8)
        try custom.write(to: active)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let marker = data.appendingPathComponent("existing-data")
        let sentinel = Data("untouched".utf8)
        try sentinel.write(to: marker)
        _ = try store.uninstall(store.removalPlan(["mysql"])) { true }
        try publish("mariadb", input: "IRNBRU_MARIADB_TEST_ROOT")
        #expect(try Data(contentsOf: active) == custom)
        #expect(try Data(contentsOf: marker) == sentinel)
        #expect(try FileManager.default.contentsOfDirectory(atPath: data.path) == ["existing-data"])
        let defaults = try String(contentsOf: active.appendingPathExtension("default"), encoding: .utf8)
        #expect(defaults.contains("bind-address = 127.0.0.1"))
        #expect(defaults.contains("!includedir /etc/my.cnf.d"))
        #expect(!defaults.contains("mysqlx-bind-address"))
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_OPENCODE_OUTPUT"] != nil))
func publishedOpencodeInventoryIncludesEvaluatedMetadata() throws {
    let directory = try #require(ProcessInfo.processInfo.environment["IRNBRU_OPENCODE_OUTPUT"])
    let resolved = try #require(realpath(directory, nil))
    defer { free(resolved) }
    let source = URL(fileURLWithPath: String(cString: resolved))
    let racks = try FileManager.default.contentsOfDirectory(at: source.appending(component: "pkg"), includingPropertiesForKeys: nil)
    let manifests = try racks.flatMap { rack in
        try FileManager.default.contentsOfDirectory(at: rack, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }.map { try Data(contentsOf: $0) }
    }
    let storeName = "formula.anomalyco.tap.opencode"
    let plan = try BottlePlan(requested: storeName, manifests: manifests)
    try generationFixture { _, store, _, _ in
        let review = try store.bottleReview(plan, job: UUID())
        _ = try store.publishBottle(plan, source: source, expectedState: review.state) { true }
        let row = try #require(store.installedBottles().packages.first { $0["name"] == storeName })
        let identity = try #require(plan.generations.first { $0.identity.name == storeName }?.identity)
        #expect(row["tapDescription"] == (try #require(identity.tap_metadata?.desc)))
        #expect(row["tapHomepage"] == (try #require(identity.tap_metadata?.homepage)))
    }
}
