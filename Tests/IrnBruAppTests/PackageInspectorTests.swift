import Foundation
import Testing
@testable import IrnBruApp

@Test func inspectorLinksToTheSameFormulaAsItsMetadata() throws {
    let page = try #require(PackageInspectorMetadata.pageURL(for: "aws-cli"))
    #expect(page.absoluteString == "https://pkg.so/brew/awscli")
    #expect(page.appendingPathExtension("json").absoluteString == "https://pkg.so/brew/awscli.json")
    #expect(PackageInspectorMetadata.pageURL(for: "../etc") == nil)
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
