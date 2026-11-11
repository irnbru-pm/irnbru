import Testing
@testable import AV5Helper

@Test @MainActor func approvalTotalsAreIndependentAndSessionOnly() {
    let counts = ApprovalCounts()
    counts.record(.automaticApproval)
    counts.record(.automaticApproval)
    counts.record(.automaticDenial)
    counts.record(.manualApproval)
    #expect(counts.titles == ["Auto-approvals: 2", "Auto-denials: 1", "Manual approvals: 1"])
    #expect(ApprovalCounts().titles == ["Auto-approvals: 0", "Auto-denials: 0", "Manual approvals: 0"])
}
