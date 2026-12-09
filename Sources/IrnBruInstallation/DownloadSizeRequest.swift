import Foundation

public struct ReviewedInput: Codable, Equatable, Sendable {
    public let url: String
    public let pin: String
    public let origin: String?

    var valid: Bool {
        func validURL(_ raw: String) -> Bool {
            guard raw.utf8.count <= 8192, let link = URLComponents(string: raw),
                  link.scheme == "https", link.host?.isEmpty == false, link.user == nil,
                  link.password == nil, link.port == nil, link.fragment == nil,
                  raw.unicodeScalars.allSatisfy({ !$0.properties.isWhitespace && $0.properties.generalCategory != .control }) else { return false }
            return link.query == nil || link.query == "REDACTED"
        }
        guard validURL(url), origin.map(validURL) != false else { return false }
        if pin == "registry metadata" { return URLComponents(string: url)?.host == "registry.npmjs.org" }
        for (prefix, length) in [("h1:", 32), ("sha512-", 64)] where pin.hasPrefix(prefix) {
            return Data(base64Encoded: String(pin.dropFirst(prefix.count)))?.count == length
        }
        return [40, 64].contains(pin.utf8.count) && pin.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    public var description: String {
        let route = origin.map { "Redirect from " + $0 + "\n    to " + url } ?? url
        return route + "\n" + pin
    }
}

public struct DownloadSizeRequest: Codable, Equatable, Error, Sendable {
    public let package: String
    public let sha256: String
    public let limit: UInt64
    public var inputs: [ReviewedInput]? = nil

    public var formattedLimit: String {
        guard let bytes = Int64(exactly: limit) else { return "\(limit) bytes" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .binary)
    }

    public func review(for base: BottleReview) throws -> BottleReview {
        guard let formula = SandboxedFormula(package),
              base.resolved == true, let item = base.packages.first(where: { $0.name == package && $0.bottleDigest == sha256 }) else { throw BottlePlan.invalid() }
        if let inputs {
            guard limit == 0, (1...8192).contains(inputs.count), inputs.allSatisfy(\.valid) else { throw BottlePlan.invalid() }
        } else {
            guard limit > (item.downloadBytes ?? (512 << 20)), Catalog.validDigest(sha256) else { throw BottlePlan.invalid() }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var binding = Data(base.digest.utf8)
        binding.append(try encoder.encode(self))
        let note = "Allow up to \(formattedLimit) (\(limit) bytes) for \(formula.source)/\(formula.name) in this install?\nSHA-256 \(sha256)"
        var review = BottleReview(current: false, upgrading: base.upgrading, previous: base.previous,
            job: base.job, requested: base.requested, packages: base.packages, preparationNotices: inputs.map { ["Additional downloads for " + formula.source + "/" + formula.name] + $0.map(\.description) } ?? [note],
            removedDestinations: [], destinations: [], state: base.state, digest: TreeManifest.hash(binding))
        review.resolved = true
        review.downloadSize = self
        return review
    }
}
