import AppKit

// Session-only totals; never retain request details or participate in authorization.
@MainActor final class ApprovalCounts {
    static let shared = ApprovalCounts()
    enum Outcome { case automaticApproval, automaticDenial, manualApproval }
    private(set) var automaticApprovals = 0
    private(set) var automaticDenials = 0
    private(set) var manualApprovals = 0

    func record(_ outcome: Outcome) {
        switch outcome {
        case .automaticApproval: automaticApprovals += 1
        case .automaticDenial: automaticDenials += 1
        case .manualApproval: manualApprovals += 1
        }
    }

    var titles: [String] {
        ["Auto-approvals: \(automaticApprovals)",
         "Auto-denials: \(automaticDenials)",
         "Manual approvals: \(manualApprovals)"]
    }
}
