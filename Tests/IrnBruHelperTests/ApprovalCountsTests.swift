import Testing
@testable import IrnBruHelper

@Test @MainActor func approvalTotalsAreIndependentAndSessionOnly() {
    let counts = ApprovalCounts()
    var flashes = 0
    counts.didAutoApprove = { flashes += 1 }
    counts.record(.automaticApproval)
    counts.record(.automaticApproval)
    counts.record(.automaticDenial)
    counts.record(.manualApproval)
    #expect(counts.rows.map(\.label) == ["Auto-approvals", "Auto-denials", "Manual approvals"])
    #expect(counts.rows.map(\.count) == [2, 1, 1])
    #expect(flashes == 2)
    #expect(ApprovalCounts().rows.map(\.count) == [0, 0, 0])
}
