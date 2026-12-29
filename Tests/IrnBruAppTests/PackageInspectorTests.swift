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

@Test(arguments: [
    ("https://github.com/cli/cli#readme", true),
    ("https://gitlab.com/gitlab-org/cli", true),
    ("https://gitlab.gnome.org/GNOME/zenity", true),
    ("https://codeberg.org/forgejo/forgejo", true),
    ("https://bitbucket.org/blaze-lib/blaze", true),
    ("https://git.sr.ht/~sircmpwn/scdoc", true),
    ("https://github.com/cli/", false),
    ("https://cli.github.com/", false),
    ("https://cli.github.io/project/docs", false),
    ("https://project.pages.gitlab.gnome.org/project/docs", false),
    ("https://github.com.example.org/cli/cli", false),
])
func inspectorLabelsRepositoryHomepages(url: String, isRepository: Bool) throws {
    let homepage = try #require(URL(string: url))
    let links = PackageInspectorMetadata.displayLinks(homepage: homepage, repository: nil)
    #expect(links.homepage == (isRepository ? nil : homepage))
    #expect(links.repository == (isRepository ? homepage : nil))
}

@Test func inspectorPreservesAnExplicitRepositoryAndDeduplicatesIdenticalLinks() throws {
    let homepage = try #require(URL(string: "https://github.com/example/project"))
    let repository = try #require(URL(string: "https://example.org/source"))
    let links = PackageInspectorMetadata.displayLinks(homepage: homepage, repository: repository)
    #expect(links.homepage == homepage)
    #expect(links.repository == repository)

    let duplicate = PackageInspectorMetadata.displayLinks(homepage: homepage, repository: homepage)
    #expect(duplicate.homepage == nil)
    #expect(duplicate.repository == homepage)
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

@Test func inspectorReadsTheInstalledExecutableSigningID() async throws {
    let files = FileManager.default
    let prefix = files.temporaryDirectory.appending(component: UUID().uuidString)
    let bin = prefix.appending(path: "opt/example/bin")
    try files.createDirectory(at: bin, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: prefix) }
    #expect(await PackageInspectorMetadata.signingIdentifier("example", prefix: prefix) == nil)
    try files.copyItem(at: URL(filePath: "/bin/echo"), to: bin.appending(component: "example"))
    #expect(await PackageInspectorMetadata.signingIdentifier("example", prefix: prefix) == "com.apple.echo")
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

@Test func inspectorUsesTheCaskEndpointForGoogleCloudCLI() async throws {
    let metadata = try await PackageInspectorMetadata.fetch("gcloud-cli", isCask: true) { url in
        if url.host == "pkg.so" { throw URLError(.resourceUnavailable) }
        #expect(url.absoluteString == "https://formulae.brew.sh/api/cask/gcloud-cli.json")
        return Data(#"{"desc":"Google Cloud CLI","homepage":"https://cloud.google.com/cli/"}"#.utf8)
    }
    #expect(metadata.summary == "Google Cloud CLI")
    #expect(metadata.source.pageURL(for: "gcloud-cli")?.absoluteString == "https://formulae.brew.sh/cask/gcloud-cli")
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

@Test(arguments: ["tool.rb", "Formula/t/tool.rb"])
func inspectorLoadsInstalledTapFormulaFromItsReceiptRevision(path: String) async throws {
    let revision = String(repeating: "a", count: 40)
    let formula = InstalledTapFormula(tap: "example/tap", name: "tool", revision: revision)
    let ruby = """
        class Tool < Formula
          desc "Package from a tap"
          homepage 'https://example.org/tool'
        end
        """
    let details = try await formula.fetch() { url in
        let base = "https://raw.githubusercontent.com/example/homebrew-tap/\(revision)/"
        guard url.absoluteString == base + path else { throw URLError(.fileDoesNotExist) }
        return Data(ruby.utf8)
    }
    #expect(details.page.absoluteString == "https://github.com/example/homebrew-tap/blob/\(revision)/\(path)")
    #expect(details.source == ruby)
}
