import Foundation
import IrnBruInstallation

// Display metadata only; installation still resolves and reviews its own package plan.
enum PackageCatalog {
    struct Package: Codable, Sendable {
        let name: String
        let desc: String?
        let homepage: String?
        var executables: [String]? = nil
    }
    static let cacheURL = URL.cachesDirectory.appending(path: "dev.mxcl.irnbru/PackageCatalog.json")

    static func decode(_ data: Data) throws -> [Package] {
        let packages = try JSONDecoder().decode([Package].self, from: data)
            .filter { BottlePlan.validName($0.name) }
        guard !packages.isEmpty else { throw URLError(.cannotDecodeContentData) }
        return packages
    }

    static func local(cacheURL: URL = cacheURL, now: Date = Date()) throws -> (packages: [Package], needsRefresh: Bool) {
        if let size = try? cacheURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
           size > 0, size <= 8 * 1024 * 1024,
           let data = try? Data(contentsOf: cacheURL), data.count <= 8 * 1024 * 1024,
           let packages = try? decode(data) {
            let modified = try? cacheURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            let age = modified.map { now.timeIntervalSince($0) } ?? .infinity
            return (packages, age < 0 || age >= 24 * 60 * 60)
        }
        guard let bundled = Bundle.module.url(forResource: "PackageCatalog", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return (try decode(Data(contentsOf: bundled)), true)
    }

    static func save(_ packages: [Package], to url: URL) throws {
        let data = try JSONEncoder().encode(packages)
        guard !packages.isEmpty, data.count <= 8 * 1024 * 1024 else { throw URLError(.dataLengthExceedsMaximum) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    @concurrent static func update(cacheURL: URL = cacheURL) async throws -> [Package] {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil; configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 60
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: URL(string: "https://formulae.brew.sh/api/formula.json")!)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              response.url?.host == "formulae.brew.sh", response.url?.scheme == "https",
              response.expectedContentLength <= 64 * 1024 * 1024 else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 64 * 1024 * 1024 else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        let packages = try decode(data)
        try Task.checkCancellation()
        try save(packages, to: cacheURL)
        return packages
    }

}
