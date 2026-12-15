import Foundation
import Testing
import Darwin
@testable import IrnBruInstallation

@Test func installedScriptRunnerRequiresProtectedExactGenerationBytes() throws {
    let resolved = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
    defer { free(resolved) }
    let root = URL(fileURLWithPath: String(cString: resolved)).appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let data = Data("signed runner fixture".utf8), digest = TreeManifest.hash(data)
    let catalog = Catalog(digest: digest, version: "1.0", size: data.count)
    let store = try InstallationStore(base: root, owner: getuid(), catalog: catalog, verify: { _ in })
    let generation = root.appendingPathComponent("pkg/bru/" + digest)
    try FileManager.default.createDirectory(at: generation, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
    let file = generation.appendingPathComponent("bru")
    try data.write(to: file)
    #expect(chmod(file.path, 0o555) == 0)
    try store.validateCLIExecutable(digest: digest)
    #expect(chmod(file.path, 0o755) == 0)
    #expect(throws: (any Error).self) { try store.validateCLIExecutable(digest: digest) }
    try Data("substituted runner".utf8).write(to: file)
    #expect(chmod(file.path, 0o555) == 0)
    #expect(throws: (any Error).self) { try store.validateCLIExecutable(digest: digest) }
    try FileManager.default.removeItem(at: file)
    try FileManager.default.createSymbolicLink(at: file, withDestinationURL: URL(fileURLWithPath: "/bin/sh"))
    #expect(throws: (any Error).self) { try store.validateCLIExecutable(digest: digest) }
    #expect(throws: (any Error).self) { try store.validateCLIExecutable(digest: "../escape") }
    for path in ["/tmp/bru", "/opt/bru/bin/other", "/opt/bru/pkg/bru/invalid/bru", "/opt/bru/pkg/bru/" + digest + "/../bru"] {
        #expect(throws: (any Error).self) { try InstallationStore.validateCLIExecutable(path) }
    }
}

@Test func bundledCLISetupVerifiesSourceAndRefusesUnrelatedCommands() throws {
    let resolved = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
    defer { free(resolved) }
    let root = URL(fileURLWithPath: String(cString: resolved)).appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try InstallationStore(base: root, owner: getuid(), catalog: .current, verify: { _ in })
    let source = root.appendingPathComponent("bundled")
    let installed = root.appendingPathComponent("bin/bru")
    let original = Data("signed CLI".utf8)
    let updated = Data("signed new".utf8)
    func verify(_ candidate: URL) throws {
        let bytes = try Data(contentsOf: candidate)
        guard bytes == original || bytes == updated else { throw InstallError.message("Invalid signature") }
    }
    func inode(_ file: URL) throws -> ino_t {
        var info = stat()
        try #require(lstat(file.path, &info) == 0)
        #expect(info.st_mode & S_IFMT == S_IFREG)
        return info.st_ino
    }
    try original.write(to: source)
    try #require(chmod(source.path, 0o755) == 0)
    try store.installCLI(source: source, verify: verify)
    #expect(try inode(installed) == inode(source))

    // A rename of the bundle entry during verification cannot redirect publication.
    for target in [source.path, "../pkg/bru/" + String(repeating: "a", count: 64) + "/bru",
                   "../cli/" + String(repeating: "b", count: 64) + "/bru"] {
        try FileManager.default.removeItem(at: installed)
        try FileManager.default.createSymbolicLink(atPath: installed.path, withDestinationPath: target)
        var verified: [URL] = []
        try store.installCLI(source: source) { candidate in
            try verify(candidate)
            verified.append(candidate)
            // The installer verifies the source before staging and checks the
            // staged inode again before publication. Race only the latter.
            guard candidate != source else { return }
            try #require(candidate != installed)
            try Data("untrusted".utf8).write(to: source, options: .atomic)
        }
        #expect(verified.count == 2)
        #expect(verified.first == source)
        #expect(try Data(contentsOf: source) == Data("untrusted".utf8))
        #expect(try Data(contentsOf: installed) == original)
        try original.write(to: source, options: .atomic)
        try #require(chmod(source.path, 0o755) == 0)
    }

    // Writable sources must be copied. A same-size change still triggers an update.
    try updated.write(to: source)
    try #require(chmod(source.path, 0o775) == 0)
    try store.installCLI(source: source, verify: verify)
    let copied = try inode(installed)
    #expect(try copied != inode(source))
    try store.installCLI(source: source, verify: verify)
    #expect(try inode(installed) == copied)
    try Data("bad update".utf8).write(to: source)
    #expect(throws: (any Error).self) { try store.installCLI(source: source, verify: verify) }
    #expect(try inode(installed) == copied)
    #expect(try Data(contentsOf: installed) == updated)
    // Exercise the destination checks with a valid source.
    try original.write(to: source, options: .atomic)
    #expect(try FileManager.default.contentsOfDirectory(atPath: installed.deletingLastPathComponent().path) == ["bru"])
    try FileManager.default.removeItem(at: installed)
    try FileManager.default.createSymbolicLink(atPath: installed.path, withDestinationPath: "/bin/sh")
    #expect(throws: (any Error).self) { try store.installCLI(source: source, verify: verify) }
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: installed.path) == "/bin/sh")
    try FileManager.default.removeItem(at: installed)
    try Data("unmanaged".utf8).write(to: installed)
    try #require(chmod(installed.path, 0o755) == 0)
    #expect(throws: (any Error).self) { try store.installCLI(source: source, verify: verify) }
    #expect(try Data(contentsOf: installed) == Data("unmanaged".utf8))
    try FileManager.default.removeItem(at: root.appendingPathComponent("bin"))
    let outside = root.appendingPathComponent("outside")
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("bin"), withDestinationURL: outside)
    #expect(throws: (any Error).self) { try store.installCLI(source: source, verify: verify) }
    #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
}

@Test func publishedRunnerAcceptsTheSignedBundledCLIWhenAvailable() throws {
    let source = URL(fileURLWithPath: "/Applications/IrnBru.app/Contents/MacOS/bru")
    guard FileManager.default.fileExists(atPath: source.path) else { return }
    let resolved = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
    defer { free(resolved) }
    let root = URL(fileURLWithPath: String(cString: resolved)).appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try InstallationStore(base: root, owner: getuid(), catalog: .current, verify: { _ in })
    let fixture = root.appendingPathComponent("fixture")
    try Data(contentsOf: source).write(to: fixture)
    try store.installCLI(source: fixture, verify: InstallationStore.verifyCLI)
    let command = root.appendingPathComponent("bin/bru").path
    try store.validateRunner(at: command)
    try Data("invalid signature".utf8).write(to: fixture)
    #expect(throws: (any Error).self) { try store.installCLI(source: fixture, verify: InstallationStore.verifyCLI) }
    try store.validateRunner(at: command)
}

@Test func shellPathSetupCreatesOnceAndPreservesForeignEntries() throws {
    let resolved = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
    defer { free(resolved) }
    let root = URL(fileURLWithPath: String(cString: resolved)).appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try InstallationStore(base: root, owner: getuid(), catalog: .current, verify: { _ in })
    let etc = root.appendingPathComponent("etc")
    try FileManager.default.createDirectory(at: etc, withIntermediateDirectories: false)
    let entry = etc.appendingPathComponent("paths.d/bru")
    try store.ensureShellPath(in: store.root)
    let expected = Data("/opt/bru/bin\n".utf8)
    #expect(try Data(contentsOf: entry) == expected)
    var original = stat(), current = stat()
    try #require(lstat(entry.path, &original) == 0)
    #expect(original.st_mode & 0o777 == 0o644)
    try store.ensureShellPath(in: store.root)
    try #require(lstat(entry.path, &current) == 0)
    #expect(current.st_ino == original.st_ino)
    try #require(chmod(entry.path, 0o600) == 0)
    try store.ensureShellPath(in: store.root)
    try #require(lstat(entry.path, &current) == 0)
    #expect(current.st_mode & 0o777 == 0o644)
    try #require(chmod(entry.path, 0o666) == 0)
    #expect(throws: (any Error).self) { try store.ensureShellPath(in: store.root) }
    try #require(chmod(entry.path, 0o644) == 0)
    let foreign = Data("/other/bin\n".utf8)
    try foreign.write(to: entry)
    #expect(throws: (any Error).self) { try store.ensureShellPath(in: store.root) }
    #expect(try Data(contentsOf: entry) == foreign)
    try FileManager.default.removeItem(at: entry)
    try FileManager.default.createSymbolicLink(at: entry, withDestinationURL: root.appendingPathComponent("missing"))
    #expect(throws: (any Error).self) { try store.ensureShellPath(in: store.root) }
    try FileManager.default.removeItem(at: entry.deletingLastPathComponent())
    try FileManager.default.createSymbolicLink(at: entry.deletingLastPathComponent(), withDestinationURL: root)
    #expect(throws: (any Error).self) { try store.ensureShellPath(in: store.root) }
    #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("bru").path))
}

@Test func isotopePublicationRequiresProtectedResourcesAndContainedLinks() throws {
    let resolved = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
    defer { free(resolved) }
    let root = URL(fileURLWithPath: String(cString: resolved)).appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try InstallationStore(base: root, owner: getuid(), catalog: .current, verify: { _ in })
    let bundle = root.appendingPathComponent("CLI.app")
    try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: false)
    let resource = bundle.appendingPathComponent("module.py")
    try Data().write(to: resource)
    try #require(chmod(resource.path, 0o644) == 0)
    let link = bundle.appendingPathComponent("module")
    try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "module.py")
    try store.validateBundlePermissions(bundle)
    try #require(chmod(resource.path, 0o666) == 0)
    #expect(throws: (any Error).self) { try store.validateBundlePermissions(bundle) }
    try #require(chmod(resource.path, 0o644) == 0)
    try FileManager.default.removeItem(at: link)
    try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "..")
    #expect(throws: (any Error).self) { try store.validateBundlePermissions(bundle) }
}
