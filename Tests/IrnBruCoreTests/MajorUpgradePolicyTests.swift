import Foundation
import IrnBruCore
import Testing

@Test func initialMajorEndsWithFirstFollowupRelease() {
    for version in ["2", "2.0", "v2.0.0", "2.0.0_1"] {
        #expect(MajorUpgradePolicy.initialMajor(installed: "1.9.3_2", candidate: version) == 2)
    }
    for version in ["2.0.1", "2.1", "1.10.0", "1.9.3_3", "HEAD"] {
        #expect(MajorUpgradePolicy.initialMajor(installed: "1.9.3", candidate: version) == nil)
    }
}

@Test func majorUpgradeDeadlineUsesEarliestEvidenceAcrossChecks() {
    let suite = UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let day: TimeInterval = 86_400
    let first = Date(timeIntervalSince1970: 2_000_000)
    func deadline(_ days: Double, catalog: Date? = nil) -> Date {
        MajorUpgradePolicy.deadline(package: "test", major: 2, catalogDate: catalog,
                                   now: first.addingTimeInterval(days * day), defaults: defaults)
    }
    #expect(deadline(0) == first.addingTimeInterval(14 * day))
    #expect(deadline(14) == first.addingTimeInterval(14 * day))
    #expect(deadline(14, catalog: first.addingTimeInterval(-day)) == first.addingTimeInterval(13 * day))
    #expect(deadline(15) == first.addingTimeInterval(13 * day))
}
