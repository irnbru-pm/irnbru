import Foundation
import Testing
@testable import IrnBruApp

@Test func inspectorLinksToTheSameFormulaAsItsMetadata() throws {
    let page = try #require(PackageInspectorMetadata.Source.pkgSo.pageURL(for: "awscli"))
    #expect(page.absoluteString == "https://pkg.so/brew/awscli")
    #expect(page.appendingPathExtension("json").absoluteString == "https://pkg.so/brew/awscli.json")
    #expect(PackageInspectorMetadata.Source.pkgSo.pageURL(for: "../etc") == nil)
}

@Test func inspectorKeepsCompleteMetadataAndResolvesOnlyExistingConfigFiles() throws {
    let home = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
    try FileManager.default.createDirectory(at: home.appending(path: ".config/gh"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    let config = home.appending(path: ".config/gh/config.yml")
    try Data().write(to: config)
    let bru = home.appending(path: "bru")
    let brewConfig = bru.appending(path: "etc/gh/config.yml")
    try FileManager.default.createDirectory(at: brewConfig.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data().write(to: brewConfig)
    let payload = Data("""
        {"homepage":"https://cli.github.com/","summary":"GitHub CLI","data":{
            "configFileLocations":{
                "unix":["$XDG_CONFIG_HOME/gh/config.yml","~/.config/gh/config.yml","~/missing","/opt/homebrew/etc/gh/config.yml"],
                "windows":"%AppData%/GitHub CLI/config.yml"
            },
            "unknown":{"nested":[true,null,42]}
        }}
        """.utf8)
    let metadata = try PackageInspectorMetadata(data: payload)
    #expect(metadata.summary == "GitHub CLI")
    #expect(metadata.homepage?.absoluteString == "https://cli.github.com/")
    let roundTrip = try #require(JSONSerialization.jsonObject(with: Data(metadata.json.utf8)) as? NSDictionary)
    #expect(roundTrip == (try JSONSerialization.jsonObject(with: payload) as? NSDictionary))
    #expect(metadata.configFiles(package: "gh", home: home, xdgConfigHome: nil, bruPrefix: bru) == [config, brewConfig])
    #expect(PackageInspectorMetadata.installedFolder("../etc") == nil)
}

@Test func inspectorResolvesOpenGraphImageAgainstTheHomepage() throws {
    let page = try #require(URL(string: "https://example.org/project/"))
    let html = """
        <meta property="og:image" content="file:///tmp/image">
        <META content='../image.png?a=1&amp;b=2' PROPERTY='og:image'>
        """
    #expect(PackageInspectorMetadata.openGraphImage(in: html, relativeTo: page)?.absoluteString ==
        "https://example.org/image.png?a=1&b=2")
    #expect(PackageInspectorMetadata.openGraphImage(in: "<title>Project</title>", relativeTo: page) == nil)
}

@Test func inspectorBuildsLatestReleaseLinkFromGitHubMetadata() throws {
    let latest = "https://github.com/cli/cli/releases/latest"
    for (json, expected) in [
        (#"{"repository":"https://github.com/cli/cli.git/","homepage":"https://github.com/other/project"}"#, latest),
        (#"{"homepage":"https://github.com/cli/cli#readme"}"#, latest),
        (#"{"repository":"https://gitlab.com/cli/cli"}"#, nil),
        (#"{"homepage":"https://github.com/cli"}"#, nil),
    ] {
        let metadata = try PackageInspectorMetadata(data: Data(json.utf8))
        #expect(metadata.releaseNotesURL?.absoluteString == expected)
    }
}

@Test func inspectorRevealsTheInstalledPackageDirectory() throws {
    let files = FileManager.default
    let prefix = files.temporaryDirectory.appending(component: UUID().uuidString).resolvingSymlinksInPath()
    let bottle = prefix.appending(path: "pkg/ack/3.10.0", directoryHint: .isDirectory)
    try files.createDirectory(at: bottle, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: prefix) }
    try files.createDirectory(at: prefix.appending(path: "opt"), withIntermediateDirectories: true)
    try files.createSymbolicLink(atPath: prefix.appending(path: "opt/ack").path, withDestinationPath: "../pkg/ack/3.10.0")
    #expect(PackageInspectorMetadata.installedFolder("ack", prefix: prefix)?.path == bottle.path)

    let digest = String(repeating: "a", count: 64)
    let isotope = prefix.appending(path: "pkg/gh/\(digest)", directoryHint: .isDirectory)
    try files.createDirectory(at: isotope, withIntermediateDirectories: true)
    #expect(PackageInspectorMetadata.installedFolder("gh", digest: digest, prefix: prefix)?.path == isotope.path)
}

@Test func inspectorFallsBackToHomebrewWhenPkgSoHasNoMetadata() async throws {
    let metadata = try await PackageInspectorMetadata.fetch("python@3.13") { url in
        switch url.absoluteString {
        case "https://pkg.so/brew/python@3.13.json":
            throw URLError(.badServerResponse)
        case "https://formulae.brew.sh/api/formula/python@3.13.json":
            return Data(#"{"desc":"Python interpreter","homepage":"https://www.python.org/","license":"Python-2.0"}"#.utf8)
        default:
            Issue.record("Unexpected request to \(url)")
            throw URLError(.badURL)
        }
    }
    #expect(metadata.summary == "Python interpreter")
    #expect(metadata.homepage?.host == "www.python.org")
    #expect(metadata.json.contains("Python-2.0"))
    #expect(metadata.source.pageURL(for: "python@3.13")?.absoluteString == "https://formulae.brew.sh/formula/python@3.13")
}

@Test func inspectorPrefersPkgSoWhenMetadataExists() async throws {
    let metadata = try await PackageInspectorMetadata.fetch("gh") { url in
        #expect(url.host == "pkg.so")
        return Data(#"{"summary":"GitHub CLI"}"#.utf8)
    }
    #expect(metadata.source == .pkgSo)
    #expect(metadata.summary == "GitHub CLI")
}

@Test func inspectorLinksRevisionOnlyCoreUpdatesToFormulaHistory() {
    func history(_ name: String, _ installed: String, _ update: String?, source: String = "Homebrew core") -> String? {
        PackagesView.Row(name: name, version: installed, source: source, updates: "", updateVersion: update)
            .formulaRevisionHistoryURL?.absoluteString
    }
    let base = "https://github.com/Homebrew/homebrew-core/commits/HEAD/Formula"
    #expect(history("node", "26.14.0", "26.14.0_1") == "\(base)/n/node.rb")
    #expect(history("libpng", "1.6_9", "1.6_10") == "\(base)/lib/libpng.rb")
    #expect(history("python@3.13", "3.13.1", "3.13.2_1") == nil)
    #expect(history("node", "26.14.0_1", "26.14.0_1") == nil)
    #expect(history("node", "26.14.0", nil) == nil)
    #expect(history("node", "26.14.0", "26.14.0_1", source: "someone/tools") == nil)
}

@Test func inspectorLoadsInstalledTapFormulaFromItsReceiptRevision() async throws {
    let prefix = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: prefix) }
    let formula = InstalledTapFormula(storeName: "formula.example.tap.tool", version: "1", tap: "example/tap",
                                      name: "tool", installedAt: nil)
    let directory = prefix.appending(path: "opt/\(formula.storeName)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let revision = String(repeating: "a", count: 40)
    let identity = ["name": formula.storeName, "version": "1", "bottle_tag": "commit-" + revision]
    let receipt = ["identity": String(decoding: try JSONEncoder().encode(identity), as: UTF8.self)]
    try JSONEncoder().encode(receipt).write(to: directory.appending(component: ".irnbru-receipt.json"))
    let ruby = """
        class Tool < Formula
          desc "Package from a tap"
          homepage 'https://example.org/tool'
        end
        """
    let details = try await formula.fetch(prefix: prefix) { url in
        let base = "https://raw.githubusercontent.com/example/homebrew-tap/\(revision)/"
        if url.absoluteString == base + "Formula/tool.rb" { throw URLError(.fileDoesNotExist) }
        #expect(url.absoluteString == base + "tool.rb")
        return Data(ruby.utf8)
    }
    #expect(details.summary == "Package from a tap")
    #expect(details.homepage?.absoluteString == "https://example.org/tool")
    #expect(details.page.absoluteString == "https://github.com/example/homebrew-tap/blob/\(revision)/tool.rb")
    #expect(details.source == ruby)
}
