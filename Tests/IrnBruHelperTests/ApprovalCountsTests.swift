import Testing
import IrnBruAuthorization
@testable import IrnBruHelper

@Test @MainActor func approvalTotalsAreIndependentAndSessionOnly() {
    let counts = ApprovalCounts()
    var flashes = 0
    counts.didAutoApprove = { flashes += 1 }
    counts.record(.automaticApproval)
    counts.record(.automaticApproval)
    counts.record(.automaticDenial)
    counts.record(.manualApproval)
    counts.record(.canceled)
    #expect(counts.rows.map(\.label) == ["Auto-approvals", "Auto-denials", "Manual approvals", "Canceled"])
    #expect(counts.rows.map(\.count) == [2, 1, 1, 1])
    #expect(flashes == 2)
    #expect(ApprovalCounts().rows.map(\.count) == [0, 0, 0, 0])
}

@Test @MainActor func packageAndScriptReviewCountOnlyPendingCallerAborts() throws {
    let counts = ApprovalCounts()
    var connected = true
    let canceled = CallerReview(counts: counts) { connected }
    canceled.begin("Run Blessed Script · demo.sh")
    connected = false
    #expect(throws: RequesterDisconnected.self) { try canceled.validate() }
    #expect(throws: RequesterDisconnected.self) { try canceled.accept() }
    canceled.finish()
    #expect(counts.canceled == 1)

    connected = true
    let accepted = CallerReview(counts: counts) { connected }
    accepted.begin("Install node")
    try accepted.accept()
    connected = false
    accepted.finish()
    #expect(counts.canceled == 1)

    let neverPresented = CallerReview(counts: counts) { false }
    neverPresented.finish()
    #expect(counts.canceled == 1)
}
