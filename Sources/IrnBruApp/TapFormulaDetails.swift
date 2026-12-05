import Foundation
import IrnBruInstallation

/// The receipt selects the revision. Formula source is displayed as text and never evaluated here.
struct InstalledTapFormula: Hashable, Sendable {
    let tap: String
    let name: String
    let revision: String

    struct Details: Equatable, Sendable {
        let source: String
        let page: URL
    }

    @concurrent func fetch(load: @Sendable (URL) async throws -> Data = { url in
        try await PackageInspectorMetadata.download(url, limit: 256 * 1024, host: "raw.githubusercontent.com").0
    }) async throws -> Details {
        guard let parts = tap.wholeMatch(of: #/([a-zA-Z0-9_-]+)/([a-zA-Z0-9_-]+)/#),
              BottlePlan.validName(name), revision.wholeMatch(of: #/[0-9a-f]{40}/#) != nil else { throw URLError(.badURL) }
        let repo = "\(parts.1)/homebrew-\(parts.2)"
        var paths = ["Formula/\(name).rb", "\(name).rb"]
        if name.hasPrefix("lib") { paths.append("Formula/lib/\(name).rb") }
        paths.append("Formula/\(name.prefix(1))/\(name).rb")
        for path in paths {
            let raw = URL(string: "https://raw.githubusercontent.com/\(repo)/\(revision)/\(path)")!
            let bytes: Data
            do { bytes = try await load(raw) }
            catch let error as URLError where error.code == .fileDoesNotExist { continue }
            guard let source = String(data: bytes, encoding: .utf8), !source.isEmpty else { throw URLError(.cannotDecodeContentData) }
            let page = URL(string: "https://github.com/\(repo)/blob/\(revision)/\(path)")!
            return Details(source: source, page: page)
        }
        throw URLError(.fileDoesNotExist)
    }
}
