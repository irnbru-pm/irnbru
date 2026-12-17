import Foundation
import Testing
@testable import IrnBruCore

private let releases = URL(string: "https://api.github.com/repos/irnbru-pm/irnbru/releases")!

private class StubGitHubAPI: GitHubAPIProtocol, @unchecked Sendable {
    override class var enabled: Bool { true }
    override class var command: String { "/bin/echo" }
}

@Test func githubAPIRouting() throws {
    final class Disabled: StubGitHubAPI, @unchecked Sendable {
        override class var enabled: Bool { false }
    }
    final class Missing: StubGitHubAPI, @unchecked Sendable {
        override class var command: String { "/missing/gh" }
    }

    #expect(GitHubAPI.configuration.protocolClasses?.first == GitHubAPIProtocol.self)
    var request = URLRequest(url: releases)
    #expect(StubGitHubAPI.canInit(with: request))
    #expect(!Disabled.canInit(with: request))
    #expect(!Missing.canInit(with: request))
    request.httpMethod = "POST"
    #expect(!StubGitHubAPI.canInit(with: request))
    for url in ["https://github.com/irnbru-pm/irnbru/releases/download/v1/app.dmg",
                "https://api.github.com/repos/other/project/releases",
                "http://api.github.com/repos/irnbru-pm/irnbru/releases"] {
        let request = URLRequest(url: try #require(URL(string: url)))
        #expect(!StubGitHubAPI.canInit(with: request))
    }
}

@Test func githubAPIUsesDefaultProfileAndPreservesHTTPStatus() async throws {
    final class Fixture: StubGitHubAPI, @unchecked Sendable {
        static let executable = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        override class var command: String { executable.path }
    }
    let script = #"""
    #!/bin/sh
    if [ "$*" = "api --hostname github.com --include /repos/irnbru-pm/irnbru/releases" ]; then
        printf 'HTTP/2.0 200 OK\nContent-Type: application/json\r\n\r\n[]'
        exit 0
    fi
    if [ "$*" != "api --hostname github.com --include /repos/irnbru-pm/irnbru/releases/tags/v1" ] ||
       [ -n "$GH_TOKEN$GITHUB_TOKEN$GH_HOST$GH_CONFIG_DIR" ] || [ "$GH_PROMPT_DISABLED" != 1 ]; then
        echo "unexpected invocation"
        exit 1
    fi
    printf 'HTTP/2.0 404 Not Found\nContent-Type: application/json\r\n\r\n{"message":"Not Found"}'
    exit 1
    """#
    try script.write(to: Fixture.executable, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: Fixture.executable) }
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: Fixture.command)
    let configuration = GitHubAPI.configuration
    configuration.protocolClasses = [Fixture.self]
    let session = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel() }
    // AppUpdater streams release metadata, while the release notes lookup uses data.
    let (bytes, metadata) = try await session.bytes(from: releases)
    #expect((metadata as? HTTPURLResponse)?.statusCode == 200)
    let body = try await bytes.reduce(into: Data()) { $0.append($1) }
    #expect(body == Data("[]".utf8))

    let (data, response) = try await session.data(from: releases.appendingPathComponent("tags/v1"))
    #expect((response as? HTTPURLResponse)?.statusCode == 404)
    #expect(response.mimeType == "application/json")
    #expect(String(decoding: data, as: UTF8.self) == #"{"message":"Not Found"}"#)
}

@Test func onlyCandidateBuildsAcceptPrereleases() {
    for version in ["1.0.0-rc.1", "1.0.0-rc.10", "1.1.0-rc.2"] {
        #expect(GitHubAPI.acceptsPrereleases(version: version))
    }
    for version in [nil, "0.6.0", "1.0.0", "1.0.0-beta.1", "1.0.0-rc1", "1.0.0-rc.0",
                    "1.0.0-rc.01", "1.0.0-rc.1-extra", "local"] {
        #expect(!GitHubAPI.acceptsPrereleases(version: version))
    }
}
