import Foundation
import IrnBruInstallation

/// Lives for one authenticated batch install, within the connection and approval
/// revision checks in Session. The installer still consumes each job’s own digest.
struct BatchApproval {
    let review: BottleReview
    let commands: [String: Set<String>]

    init(_ review: BottleReview, links: [String: Set<String>]) {
        self.review = review
        var commands: [String: Set<String>] = [:]
        for name in review.requested.components(separatedBy: "\n") {
            guard let qualified = SandboxedFormula.qualifiedName(for: name),
                  review.formulaSources?[name] != nil,
                  let rack = qualified.split(separator: "/").last else { continue }
            // Display a proposal even for a first install with no Homebrew links.
            // Only an exact match can use this authorization at publication.
            let paths = links[String(rack)] ?? ["bin/" + rack]
            guard !paths.isEmpty,
                  paths.allSatisfy({ path in
                      let parts = path.components(separatedBy: "/")
                      return parts.count == 2 && ["bin", "sbin"].contains(parts[0]) && BottlePlan.validName(parts[1])
                  }) else { continue }
            commands[name] = paths
        }
        self.commands = commands
    }

    // A preparation failure can remove roots. Reuse consent only for a subset
    // of the very same plan, including pins, download inputs, hooks and inventory.
    func coversRetry(_ next: BatchApproval) -> Bool {
        let other = next.review
        guard !review.upgrading, review.resolved == true, other.resolved == true, review.state == other.state,
              !other.upgrading, other.removing != true, other.downloadSize == nil,
              other.running == nil, other.removedDestinations.isEmpty,
              Set(other.destinations).isSubset(of: review.destinations),
              Set(other.requested.components(separatedBy: "\n")).isSubset(of: review.requested.components(separatedBy: "\n")),
              next.commands.allSatisfy({ commands[$0.key] == $0.value }) else { return false }
        let pins = Dictionary(uniqueKeysWithValues: review.packages.map { ($0.name, $0.resolutionDigest) })
        return other.packages.allSatisfy { item in
            guard let pin = item.resolutionDigest else { return false }
            return pins[item.name] == pin
        }
    }

    func coversPublication(_ prepared: BottleReview) -> Bool {
        let skipped = prepared.skippedPackages ?? [:]
        let surviving = commands.filter { skipped[$0.key] == nil }
        guard review.resolved == true, !review.upgrading, review.job == prepared.job,
              let request = try? BottlePlan.survivingRequest(review.requested, skipped: skipped, batch: true),
              request == prepared.requested,
              review.postInstallHooks == nil, prepared.running == nil, prepared.removedDestinations.isEmpty,
              !prepared.upgrading, prepared.removing != true, prepared.resolved != true,
              !surviving.isEmpty || (!skipped.isEmpty && prepared.formulaReviews == nil && prepared.formulaFiles == nil),
              !prepared.previous.contains(where: { commands[$0.name] != nil }) else { return false }
        let files = prepared.formulaFiles ?? [:], evidence = prepared.formulaReviews ?? [:]
        guard Set(files.keys) == Set(surviving.keys), Set(evidence.keys) == Set(surviving.keys) else { return false }
        for (name, paths) in surviving {
            guard let staged = files[name], Set(staged) == paths,
                  !prepared.destinations.contains("/opt/bru/var/" + name),
                  let formula = evidence[name], formula.source == review.formulaSources?[name],
                  formula.ran_post_install != true, formula.uses_keg_alias != true,
                  paths.allSatisfy({ prepared.destinations.contains("/opt/bru/" + $0) }) else { return false }
        }
        return true
    }
}
