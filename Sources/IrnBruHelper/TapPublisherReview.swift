import IrnBruInstallation

/// For tap formulae and tap casks the recipe supplies both the download
/// location and the expected content. Neither independently identifies a publisher.
struct TapPublisherReview {
    struct Item {
        let name: String
        let evidence: String
        var message: String {
            "Publisher unverified for \(name). The tap supplies both the download URL and the \(evidence)."
        }
    }

    let items: [String: Item]

    init?(_ review: BottleReview?) {
        guard let review, !review.current, review.removing != true, review.cleaning != true else { return nil }
        var items = [String: Item]()
        for package in review.packages {
            guard let name = SandboxedFormula.qualifiedName(for: package.name) else { continue }
            if package.retained == true, package.formula == nil,
               review.previous.contains(where: { $0.name == package.name && $0.version == package.version }) { continue }
            // After preparation the digest identifies the archive, even for a Git pin.
            let git = package.bottleDigest.count == 40 || review.formulaReviews?[package.name]?.git_revision != nil
            items[package.name] = Item(name: name, evidence: git ? "Git commit" : "checksum")
        }
        guard !items.isEmpty else { return nil }
        self.items = items
    }

    var summary: String {
        if items.count == 1, let item = items.values.first { return item.message }
        let checks = Set(items.values.map(\.evidence))
        let evidence = checks.count == 1 ? (checks.contains("checksum") ? "checksums" : "Git commits") : "checksums or Git commits"
        return "Publishers unverified for \(items.count) packages. The taps supply both the download URLs and the \(evidence). See Verification."
    }

    var messages: [String] { items.values.map(\.message).sorted() }
}
