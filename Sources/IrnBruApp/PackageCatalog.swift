import Foundation
import IrnBruInstallation

// Display metadata only; installation still resolves and reviews its own package plan.
enum PackageCatalog {
    struct Package: Codable, Sendable {
        let name: String
        let desc: String?
        let homepage: String?
        var isCask: Bool? = nil
        var executables: [String]? = nil
        var aliases: [String]? = nil

        var displayVersionSuffix: String? {
            if let at = name.lastIndex(of: "@") {
                let suffix = String(name[at...])
                return Self.isVersionSuffix(suffix) ? suffix : nil
            }
            let suffixes = (aliases ?? []).filter { $0.hasPrefix(name + "@") }
                .map { String($0.dropFirst(name.count)) }.filter(Self.isVersionSuffix)
            guard let longest = suffixes.max(by: { $0.count < $1.count }),
                  suffixes.allSatisfy({ $0 == longest || longest.hasPrefix($0 + ".") }) else { return nil }
            return longest
        }

        private static func isVersionSuffix(_ suffix: String) -> Bool {
            suffix.wholeMatch(of: /@[0-9]+(?:\.[0-9]+)*/) != nil
        }

        func matchingAlias(_ normalizedQuery: String) -> String? {
            aliases?.first { $0.lowercased() == normalizedQuery }
        }
    }
    static let cacheURL = URL.cachesDirectory.appending(path: "dev.mxcl.irnbru/PackageCatalog-v2.json")

    static func decode(_ data: Data) throws -> [Package] {
        let packages = try JSONDecoder().decode([Package].self, from: data)
            .filter { BottlePlan.validName($0.name) }
        guard !packages.isEmpty else { throw URLError(.cannotDecodeContentData) }
        return packages
    }

    // Search hints only. The worker checks fresh, platform-specific metadata on install.
    static func binaryCasks(_ data: Data) throws -> [Package] {
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw URLError(.cannotDecodeContentData)
        }
        return rows.compactMap { row in
            guard let token = row["token"] as? String, BottlePlan.validName(token),
                  let artifacts = row["artifacts"] as? [[String: Any]],
                  artifacts.allSatisfy({ $0["binary"] != nil || $0["generate_completions_from_executable"] != nil || $0["zap"] != nil }),
                  artifacts.contains(where: { $0["binary"] != nil }) else { return nil }
            let commands = artifacts.compactMap { artifact -> String? in
                guard let source = (artifact["binary"] as? [String])?.first else { return nil }
                return ((artifact["target"] as? String ?? source) as NSString).lastPathComponent
            }
            return Package(name: token, desc: row["desc"] as? String, homepage: row["homepage"] as? String,
                           isCask: true, executables: commands)
        }
    }

    static func local(cacheURL: URL = cacheURL, now: Date = Date()) throws -> (packages: [Package], needsRefresh: Bool) {
        if let cached = cachedData(at: cacheURL, limit: 8 * 1024 * 1024, now: now),
           let packages = try? decode(cached.data) {
            return (packages, cached.needsRefresh)
        }
        guard let bundled = Bundle.module.url(forResource: "PackageCatalog", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return (try decode(Data(contentsOf: bundled)), true)
    }

    static func cachedData(at url: URL, limit: Int, now: Date = Date()) -> (data: Data, needsRefresh: Bool)? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize, size > 0, size <= limit,
              let data = try? Data(contentsOf: url), data.count <= limit else { return nil }
        let age = values.contentModificationDate.map { now.timeIntervalSince($0) } ?? .infinity
        return (data, age < 0 || age >= 24 * 60 * 60)
    }

    static func save(_ packages: [Package], to url: URL) throws {
        let data = try JSONEncoder().encode(packages)
        guard !packages.isEmpty, data.count <= 8 * 1024 * 1024 else { throw URLError(.dataLengthExceedsMaximum) }
        try writeCache(data, to: url)
    }

    static func writeCache(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    @concurrent static func update(cacheURL: URL = cacheURL) async throws -> [Package] {
        let url = URL(string: "https://formulae.brew.sh/api/formula.json")!
        async let formulaData = download(url, limit: 64 * 1024 * 1024)
        async let caskData = download(URL(string: "https://formulae.brew.sh/api/cask.json")!, limit: 32 * 1024 * 1024)
        var packages = try await decode(formulaData)
        let formulaNames = Set(packages.map(\.name))
        let casks: [Package]
        do {
            casks = try await binaryCasks(caskData)
        } catch {
            let previous = try? local(cacheURL: cacheURL).packages
            casks = previous?.filter { $0.isCask == true } ?? []
            try Task.checkCancellation()
            return packages + casks.filter { !formulaNames.contains($0.name) }
        }
        packages += casks.filter { !formulaNames.contains($0.name) }
        try Task.checkCancellation()
        try save(packages, to: cacheURL)
        return packages
    }

    @concurrent static func download(_ url: URL, limit: Int) async throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil; configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 60
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              response.url?.host == url.host, response.url?.scheme == "https",
              response.expectedContentLength <= limit else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return data
    }
}
