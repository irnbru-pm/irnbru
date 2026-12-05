import Foundation
import IrnBruInstallation

/// The receipt selects the revision. Formula source is displayed as text and never evaluated here.
struct InstalledTapFormula: Hashable, Sendable {
    let storeName: String
    let version: String
    let tap: String
    let name: String
    let installedAt: Date?

    enum State: Equatable {
        case loading, unavailable
        case loaded(Details)

        var details: Details? {
            if case .loaded(let details) = self { return details }
            return nil
        }
    }

    struct Details: Equatable, Sendable {
        let source: String
        let page: URL
        let summary: String?
        let homepage: URL?
    }

    @concurrent func fetch(prefix: URL = URL(filePath: "/opt/bru"),
                           load: @Sendable (URL) async throws -> Data = { url in
                               try await PackageInspectorMetadata.download(url, limit: 256 * 1024, host: "raw.githubusercontent.com").0
                           }) async throws -> Details {
        struct Receipt: Decodable { let identity: String }
        struct Identity: Decodable { let name, version, bottle_tag: String }
        guard let parts = tap.wholeMatch(of: #/([a-zA-Z0-9_-]+)/([a-zA-Z0-9_-]+)/#),
              BottlePlan.validName(name), BottlePlan.validName(storeName),
              let folder = PackageInspectorMetadata.installedFolder(storeName, prefix: prefix) else { throw URLError(.badURL) }
        let file = folder.appending(component: ".irnbru-receipt.json")
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: 8 * 1024 * 1024 + 1), data.count <= 8 * 1024 * 1024 else {
            throw URLError(.dataLengthExceedsMaximum)
        }
        let decoder = JSONDecoder()
        let receipt = try decoder.decode(Receipt.self, from: data)
        let identity = try decoder.decode(Identity.self, from: Data(receipt.identity.utf8))
        guard identity.name == storeName, identity.version == version,
              let tag = identity.bottle_tag.wholeMatch(of: #/(?:commit|tap)-([0-9a-f]{40})/#) else {
            throw URLError(.cannotDecodeContentData)
        }
        let repo = "\(parts.1)/homebrew-\(parts.2)"
        for path in ["Formula/\(name).rb", "\(name).rb"] {
            let raw = URL(string: "https://raw.githubusercontent.com/\(repo)/\(tag.1)/\(path)")!
            let bytes: Data
            do { bytes = try await load(raw) }
            catch let error as URLError where error.code == .fileDoesNotExist { continue }
            guard let source = String(data: bytes, encoding: .utf8), !source.isEmpty else { throw URLError(.cannotDecodeContentData) }
            let page = URL(string: "https://github.com/\(repo)/blob/\(tag.1)/\(path)")!
            // Only present literal declarations. Computed values remain visible in the complete formula.
            let literal = #/(?m)^[ \t]*(desc|homepage)[ \t]+(?:"([^"\\\r\n]*)"|'([^'\\\r\n]*)')[ \t]*(?:\#[^\r\n]*)?\r?$/#
            var fields: [String: String] = [:]
            for match in source.matches(of: literal) {
                guard let value = match.2 ?? match.3, match.2 == nil || !value.contains("#{") else { continue }
                fields[String(match.1)] = String(value)
            }
            return Details(source: source, page: page, summary: fields["desc"],
                           homepage: PackageInspectorMetadata.webURL(fields["homepage"]))
        }
        throw URLError(.fileDoesNotExist)
    }
}
