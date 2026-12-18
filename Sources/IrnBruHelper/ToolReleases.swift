import Foundation
import IrnBruInstallation

actor ToolReleases {
    static let shared = ToolReleases()
    typealias Lookup = @Sendable (ManagedPackage) async throws -> Catalog
    private let lookup: Lookup
    private var cached: [ManagedPackage: (until: ContinuousClock.Instant, release: Catalog?)] = [:]
    private var pending: [ManagedPackage: Task<Catalog?, Never>] = [:]

    init(lookup: @escaping Lookup = ToolReleases.fetch) { self.lookup = lookup }

    func invalidate() { cached.removeAll() }

    func resolve(_ state: InstallationState, for package: ManagedPackage) async throws -> InstallationState {
        guard package.manifestURL != nil else { return state }
        let release = await candidate(for: package)
        return try state.selecting(release, for: package, failure: release == nil ? "Release check unavailable or incompatible" : nil)
    }

    private func candidate(for package: ManagedPackage) async -> Catalog? {
        if let item = cached[package], item.until > .now { return item.release }
        if let task = pending[package] { return await task.value }
        let task = Task { try? await lookup(package) }
        pending[package] = task
        let result = await task.value
        pending[package] = nil
        cached[package] = (.now.advanced(by: .seconds(result == nil ? 60 : 1200)), result)
        return result
    }

    static func fetch(_ package: ManagedPackage) async throws -> Catalog {
        guard let url = package.manifestURL else { throw URLError(.badURL) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = 12
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.scheme == "https",
              ["github.com", "release-assets.githubusercontent.com"].contains(response.url?.host ?? "") else {
            throw URLError(.badServerResponse)
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 32768 else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return try JSONDecoder().decode(IsotopeRelease.self, from: data).candidate(for: package)
    }
}
