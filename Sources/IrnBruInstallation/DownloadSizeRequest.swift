import Foundation

public struct DownloadSizeRequest: Codable, Equatable, Error, Sendable {
    public let package: String
    public let sha256: String
    public let limit: UInt64

    public var formattedLimit: String {
        guard let bytes = Int64(exactly: limit) else { return "\(limit) bytes" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .binary)
    }

    public func review(for base: BottleReview) throws -> BottleReview {
        guard limit > 512 << 20, let formula = SandboxedFormula(package),
              base.resolved == true, base.packages.contains(where: { $0.name == package && $0.bottleDigest == sha256 }),
              Catalog.validDigest(sha256) else { throw BottlePlan.invalid() }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var binding = Data(base.digest.utf8)
        binding.append(try encoder.encode(self))
        let note = "Allow up to \(formattedLimit) (\(limit) bytes) for \(formula.source)/\(formula.name) in this install? The standard download limit is 512 MiB.\nSHA-256 \(sha256)"
        var review = BottleReview(current: false, upgrading: base.upgrading, previous: base.previous,
            job: base.job, requested: base.requested, packages: base.packages, preparationNotices: [note],
            removedDestinations: [], destinations: [], state: base.state, digest: TreeManifest.hash(binding))
        review.resolved = true
        review.downloadSize = self
        return review
    }
}
