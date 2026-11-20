import Foundation
import IrnBruInstallation

enum PackageDiscovery {
    private struct Feed: Decodable {
        struct Entry: Decodable {
            let provider: String
            let packageKey: String
            let tap: String?
        }
        let schema: Int
        let recentlyDiscovered: [Entry]
        let trending: [Entry]
    }

    private static let cacheURL = PackageCatalog.cacheURL.deletingLastPathComponent().appending(path: "PackageDiscovery.json")
    private static let sizeLimit = 2 * 1024 * 1024

    static func names(in data: Data) throws -> [String] {
        let feed = try JSONDecoder().decode(Feed.self, from: data)
        guard feed.schema == 1 else { throw URLError(.cannotDecodeContentData) }
        var seen = Set<String>()
        return (feed.recentlyDiscovered + feed.trending).compactMap { entry in
            guard entry.provider == "brew", entry.tap == nil, entry.packageKey.hasPrefix("brew:") else { return nil }
            let name = String(entry.packageKey.dropFirst("brew:".count))
            guard BottlePlan.validName(name), seen.insert(name).inserted else { return nil }
            return name
        }
    }

    static func local() -> (names: [String], needsRefresh: Bool)? {
        guard let cached = PackageCatalog.cachedData(at: cacheURL, limit: sizeLimit),
              let names = try? names(in: cached.data) else { return nil }
        return (names, cached.needsRefresh)
    }

    @concurrent static func update() async throws -> [String] {
        let url = URL(string: "https://pkg.so/new-and-trending.json")!
        let data = try await PackageCatalog.download(url, limit: sizeLimit)
        let names = try names(in: data)
        try Task.checkCancellation()
        try? PackageCatalog.writeCache(data, to: cacheURL)
        return names
    }
}
