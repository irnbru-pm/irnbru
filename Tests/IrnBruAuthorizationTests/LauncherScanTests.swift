import Foundation
import Security
import Testing
@testable import IrnBruAuthorization

@Test func signedLauncherIdentityUsesSealedNamesOnlyForBundles() throws {
    let designated = "shared vendor requirement"
    func metadata(_ executable: String) -> [CFString: Any] {
        [kSecCodeInfoPList: ["CFBundleIdentifier": "com.example.helper", "CFBundleExecutable": executable],
         kSecCodeInfoMainExecutable: URL(fileURLWithPath: "/Example.app/Contents/MacOS/" + executable)]
    }
    let info = metadata("Agent")
    let agent = try #require(SignedLauncherIdentity(designated: designated, information: info, isBundle: true))
    let gpu = try #require(SignedLauncherIdentity(designated: designated, information: metadata("GPU"), isBundle: true))
    #expect(agent.key != gpu.key)
    #expect(agent.key != SignedLauncherIdentity(designated: "another signer", information: info, isBundle: true)?.key)
    #expect(SignedLauncherIdentity(designated: designated, information: info, isBundle: false)?.key == designated)
    var mismatch = info
    mismatch[kSecCodeInfoMainExecutable] = URL(fileURLWithPath: "/different-name")
    #expect(SignedLauncherIdentity(designated: designated, information: mismatch, isBundle: true) == nil)
}

// Set these to exercise the real macOS seal and live-code checks against a running nested helper.
@Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_TEST_LAUNCHER_APP"] != nil))
func selectedNestedExecutableRepresentsItsSignedParent() async throws {
    let env = ProcessInfo.processInfo.environment
    let path = try #require(env["IRNBRU_TEST_LAUNCHER_APP"])
    let pid = try #require(env["IRNBRU_TEST_HELPER_PID"].flatMap(Int32.init))
    let execution = try ProcessExecution.capture(pid)
    let scan = try await LauncherScan.inspect(URL(fileURLWithPath: path))
    let relative = String(execution.path.dropFirst(path.count + 1))
    let helper = try #require(scan.preferences.helpers[relative])
    if execution.path.hasSuffix("/Codex (Aperitif)") {
        let gpu = try #require(scan.preferences.helpers.first { $0.key.hasSuffix("/Codex (Aperitif GPU)") })
        #expect(helper != gpu.value)
        #expect(helper.contains("com.openai.codex.helper"))
        #expect(helper.contains("Codex (Aperitif)"))
    }
    var settings = LauncherSettings()
    let independent = try verifiedLaunchers(execution, settings: settings)
    #expect(!independent.contains { $0.requirement == scan.requirement })
    var selected = scan.preferences
    selected.helpers = [relative: helper]
    selected.selectedHelpers = [helper: .init(name: "Helper", signer: nil)]
    selected.selectedHelpers?[helper]?.approvedException = scan.preferences.scannedExceptions?[relative]
    settings.launchers[scan.requirement] = selected.forStorage()
    let associated = try verifiedLaunchers(execution, settings: settings)
    #expect(associated.first?.requirement == scan.requirement)
    let original = try #require(scan.designatedRequirement)
    let helperRequirement = try #require(scan.designatedRequirements[helper])
    var legacy = selected
    let oldLocation = "Contents/PreviousVersion/" + URL(fileURLWithPath: relative).lastPathComponent
    legacy.helpers = [oldLocation: helperRequirement]
    legacy.helperSigners = nil
    legacy.selectedHelpers = nil
    legacy.automaticSigningSlot = 2
    var migrated = LauncherSettings()
    migrated.launchers[original] = legacy
    try migrated.upgradePathSelections()
    let saved = try #require(migrated.launchers[scan.requirement])
    #expect(saved.automaticSigningSlot == 2)
    #expect(saved.selectedHelpers?.keys.sorted() == [helper])
    #expect(saved.path.isEmpty && saved.helpers.isEmpty)
    let restored = try verifiedLaunchers(execution, settings: migrated)
    #expect((restored.first?.requirement == scan.requirement) == (scan.preferences.scannedExceptions?[relative] == nil))
    let once = migrated
    try migrated.upgradePathSelections()
    #expect(migrated == once)
    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes
    let json = try encoder.encode(migrated)
    let stored = String(decoding: json, as: UTF8.self)
    #expect(!stored.contains(path) && !stored.contains("Contents/"))
    #expect(try JSONDecoder().decode(LauncherSettings.self, from: json) == migrated)
    let rule = LauncherRule(access: .noAccess, denial: .noAccess, runtime: .hardened)
    var gate = GateConfiguration(launchers: [original: rule], legacyLauncherKeys: [original])
    gate.upgradeLauncherKeys(in: migrated)
    #expect(gate.launchers == [scan.requirement: rule])
    settings.launchers[scan.requirement]?.selectedHelpers = [:]
    #expect(try verifiedLaunchers(execution, settings: settings) == independent)
}

// The fixture is a signed bundled ripgrep. Its copy waits on stdin without touching user files.
@Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_TEST_RG_APP"] != nil))
func outsideHelperRequiresSelectedSignerAndInstalledParent() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["IRNBRU_TEST_RG_APP"])
    let root = URL(fileURLWithPath: path)
    let resource = root.appendingPathComponent("Contents/Resources/rg").resolvingSymlinksInPath()
    let relative = String(resource.path.dropFirst(root.path.count + 1))
    let scan = try await LauncherScan.inspect(root)
    let helper = try #require(scan.preferences.helpers[relative])
    let signer = try #require(scan.preferences.helperSigners?[relative])
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let copy = folder.appendingPathComponent("renamed-ripgrep")
    try FileManager.default.copyItem(at: root.appendingPathComponent(relative), to: copy)
    let process = Process()
    process.executableURL = copy; process.arguments = ["pattern", "-"]
    let input = Pipe(); process.standardInput = input
    try process.run()
    defer { try? input.fileHandleForWriting.close(); process.waitUntilExit() }
    let execution = try ProcessExecution.capture(process.processIdentifier)
    var settings = LauncherSettings()
    #expect(try await LauncherScan.inspect(copy).requirement == helper)
    var prefs = scan.preferences
    prefs.helpers = [relative: helper]; prefs.helperSigners = [relative: signer]
    func representsParent() throws -> Bool {
        settings.launchers = [scan.requirement: prefs.forStorage()]
        return try verifiedLaunchers(execution, settings: settings).first?.requirement == scan.requirement
    }
    #expect(try !representsParent())
    prefs.selectedHelpers = [helper: .init(name: "rg", signer: signer)]
    prefs.selectedHelpers?[helper]?.allowOutsideBundle = true
    prefs.selectedHelpers?[helper]?.approvedException = scan.preferences.scannedExceptions?[relative]
    #expect(try representsParent())
    prefs.parentSigner?.identifier = "wrong"
    #expect(try !representsParent())
    prefs.parentSigner = scan.preferences.parentSigner
    prefs.helperSigners?[relative]?.team = "wrong"
    #expect(try !representsParent())
    prefs.helperSigners?[relative] = signer
    let endorsed = prefs.selectedHelpers
    prefs.selectedHelpers = nil
    prefs.helpers.removeAll()
    #expect(try !representsParent())
    prefs.helpers[relative] = helper
    prefs.selectedHelpers = endorsed
    prefs.bundleIdentifier = "invalid.missing.app"
    #expect(try !representsParent())
}

@Test func ordinaryUnsignedExecutablesCannotEnrollByPath() async throws {
    let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.copyItem(at: URL(fileURLWithPath: CommandLine.arguments[0]), to: copy)
    defer { try? FileManager.default.removeItem(at: copy) }
    #expect(!ProtectedLauncher.accepts(copy))
    #expect(!ProtectedLauncher.accepts(URL(fileURLWithPath: "/opt/bru-other/bin/rg")))
    await #expect(throws: AuthorizationFailure.self) { try await LauncherScan.inspect(copy) }
}

// A real bottle exercises the installed bin symlink, permissions, and kernel process path.
@Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/opt/bru/bin/rg")))
func protectedBottleLauncherRequiresExactEnrollment() async throws {
    let bin = URL(fileURLWithPath: "/opt/bru/bin/rg")
    let scan = try await LauncherScan.inspect(bin)
    #expect(scan.preferences.path == bin.resolvingSymlinksInPath().path)
    #expect(scan.preferences.parentSigner == nil)
    let process = Process()
    process.executableURL = bin
    process.arguments = ["pattern", "-"]
    let input = Pipe()
    process.standardInput = input
    try process.run()
    defer { try? input.fileHandleForWriting.close(); process.waitUntilExit() }
    let execution = try ProcessExecution.capture(process.processIdentifier)
    var settings = LauncherSettings()
    #expect(try verifiedLaunchers(execution, settings: settings).isEmpty)
    settings.launchers[scan.requirement] = scan.preferences
    let launcher = try #require(verifiedLaunchers(execution, settings: settings).first)
    #expect(launcher.requirement == scan.requirement)
    #expect(launcher.runtime == .protectedInstallation)
    var evidence = ExecutionEvidence(kind: .github, target: execution, targetCodeHash: Data(), ancestors: [],
                                     launchers: [launcher], arguments: ["pr", "list"], workingDirectory: "/")
    evidence.settings = settings
    let request = try CredentialRequest(operation: .use, key: "GH_TOKEN_TEST", credentialRevision: UUID(), evidence: evidence)
    #expect(GateConfiguration().decision(for: request) == .allow)
    #expect(GateConfiguration(defaultDenial: .noAccess).decision(for: request) == .deny)
    settings.launchers[scan.requirement]?.path = bin.path + "-other"
    #expect(try verifiedLaunchers(execution, settings: settings).isEmpty)
}

@Test func legacyLibraryApprovalMigratesOnlyToPreviouslyEndorsedMatchingHelpers() throws {
    let json = """
    {"name":"App","path":"","helpers":{},"allowLibraryValidationDisabled":true,
     "selectedHelpers":{"agent":{"name":"Agent"},"other":{"name":"Other"},"safe":{"name":"Safe"}}}
    """
    var prefs = try JSONDecoder().decode(LauncherPreferences.self, from: Data(json.utf8))
    var scan = LauncherPreferences(name: "App", path: "")
    scan.helpers = ["a": "agent", "b": "other", "c": "unselected", "d": "safe"]
    scan.scannedExceptions = ["a": .hardenedWithLibraryValidationDisabled, "b": .hardenedRuntimeMissing,
                              "c": .hardenedWithLibraryValidationDisabled]
    prefs.migrateLibraryValidation(from: scan)
    #expect(prefs.selectedHelpers?["agent"]?.admits(.hardenedWithLibraryValidationDisabled) == true)
    #expect(prefs.selectedHelpers?["other"]?.approvedException == nil)
    #expect(prefs.selectedHelpers?["unselected"] == nil)
    scan.scannedExceptions?["d"] = .hardenedWithLibraryValidationDisabled
    prefs = try JSONDecoder().decode(LauncherPreferences.self, from: JSONEncoder().encode(prefs))
    prefs.migrateLibraryValidation(from: scan)
    #expect(prefs.selectedHelpers?["safe"]?.approvedException == nil)
}

@Test func appleToolShimIsNotPython() async {
    await #expect(throws: AuthorizationFailure.self) {
        try await LauncherScan.inspect(URL(fileURLWithPath: "/usr/bin/python3"))
    }
}

@Test func onlyReviewedBottleExecutablesCanShareToolIdentity() {
    func tool(_ suffix: String) -> ToolLauncher? {
        ToolLauncher.bottle(at: URL(fileURLWithPath: "/opt/bru/pkg/" + suffix))
    }
    #expect(tool("node/22/bin/node") == .node)
    #expect(tool("other/22/bin/node") == nil)
    #expect(tool("uv/1/bin/python") == nil)
    #expect(tool("uv/1/bin/uvx") == .uvx)
    #expect(tool("python@3.13/3.13.3/Frameworks/Python.framework/Versions/3.13/bin/python3.13") == .python)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_TEST_VENDOR_NODE"] != nil))
func signedNodeAndEnrolledBottleUseSamePolicyWithTheirOwnRuntime() async throws {
    let vendor = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["IRNBRU_TEST_VENDOR_NODE"]))
    let scan = try await LauncherScan.inspect(vendor)
    #expect(scan.requirement == ToolLauncher.node.key)
    let bottle = URL(fileURLWithPath: "/opt/bru/bin/node")
    let enrolled = try await LauncherScan.inspect(bottle)
    #expect(enrolled.requirement == scan.requirement)
    var settings = LauncherSettings()
    settings.launchers[enrolled.requirement] = enrolled.preferences.forStorage()
    for url in [vendor, bottle] {
        let process = Process()
        process.executableURL = url
        process.arguments = ["-e", "setInterval(() => {}, 10000)"]
        try process.run()
        defer { process.terminate(); process.waitUntilExit() }
        let execution = try ProcessExecution.capture(process.processIdentifier)
        let launcher = try #require(verifiedLaunchers(execution, settings: settings).first)
        #expect(launcher.requirement == scan.requirement)
        #expect((launcher.runtime == .protectedInstallation) == (url == bottle))
        var evidence = ExecutionEvidence(kind: .github, target: execution, targetCodeHash: Data(), ancestors: [],
                                         launchers: [launcher], arguments: [], workingDirectory: "/")
        evidence.settings = settings
        #expect(evidence.admitsLauncher(launcher) == (launcher.runtime == .protectedInstallation || launcher.runtime == .hardened))
    }
}

@Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/Applications/Xcode.app/Contents/Developer/usr/bin/python3")))
func xcodePythonScanMatchesRunningInterpreter() async throws {
    let url = URL(fileURLWithPath: "/Applications/Xcode.app/Contents/Developer/usr/bin/python3")
    let scan = try await LauncherScan.inspect(url)
    #expect(scan.requirement == ToolLauncher.python.key)
    var settings = LauncherSettings()
    settings.launchers[scan.requirement] = scan.preferences.forStorage()
    let process = Process()
    process.executableURL = url
    process.arguments = ["-c", "import time; print(1, flush=True); time.sleep(30)"]
    let ready = Pipe()
    process.standardOutput = ready
    try process.run()
    defer { process.terminate(); process.waitUntilExit() }
    #expect(ready.fileHandleForReading.availableData == Data("1\n".utf8))
    let execution = try ProcessExecution.capture(process.processIdentifier)
    #expect(try verifiedLaunchers(execution, settings: settings).first?.requirement == scan.requirement)
}

// Point these at unpacked official macOS release artifacts to exercise Security.framework.
@Test(arguments: ["python", "uv", "uvx", "deno", "bun"].filter {
    ProcessInfo.processInfo.environment["IRNBRU_TEST_VENDOR_" + $0.uppercased()] != nil
})
func vendorReleaseScansAsExpectedTool(tool: String) async throws {
    let path = try #require(ProcessInfo.processInfo.environment["IRNBRU_TEST_VENDOR_" + tool.uppercased()])
    let launcher = try await LauncherScan.inspect(URL(fileURLWithPath: path))
    #expect(launcher.requirement == ToolLauncher(rawValue: tool)?.key)
}

@Test func adHocPythonWithMatchingIdentifierCannotEnroll() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let executable = directory.appendingPathComponent("python3")
    try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: executable)
    let sign = Process()
    sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
    sign.arguments = ["--force", "--sign", "-", "--identifier", "python3", executable.path]
    try sign.run()
    sign.waitUntilExit()
    try #require(sign.terminationStatus == 0)
    await #expect(throws: AuthorizationFailure.self) { try await LauncherScan.inspect(executable) }
}
