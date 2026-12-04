import AppKit
import IrnBruAuthorization

// Session-only totals; never retain request details or participate in authorization.
@MainActor final class ApprovalCounts {
    static let shared = ApprovalCounts()
    enum Outcome { case automaticApproval, automaticDenial, manualApproval, canceled }
    private(set) var automaticApprovals = 0
    private(set) var automaticDenials = 0
    private(set) var manualApprovals = 0

    private(set) var canceled = 0

    var didAutoApprove: () -> Void = {}

    func record(_ outcome: Outcome) {
        switch outcome {
        case .automaticApproval:
            automaticApprovals += 1
            didAutoApprove()
        case .automaticDenial: automaticDenials += 1
        case .manualApproval: manualApprovals += 1
        case .canceled: canceled += 1
        }
    }

    var rows: [(label: String, count: Int)] {
        [("Auto-approvals", automaticApprovals),
         ("Auto-denials", automaticDenials),
         ("Manual approvals", manualApprovals),
         ("Canceled", canceled)]
    }
}

// One manual review, from queuing through its final pre-commit check.
@MainActor final class CallerReview {
    private let isConnected: () -> Bool
    private let counts: ApprovalCounts
    private let id = UUID()
    private static var pending: [UUID: String] = [:]
    static var pendingNames: [String] { Array(pending.values) }

    init(counts: ApprovalCounts = .shared, isConnected: @escaping () -> Bool) {
        self.counts = counts
        self.isConnected = isConnected
    }

    func begin(_ name: String) { Self.pending[id] = name }

    func validate() throws {
        guard isConnected() else {
            if Self.pending.removeValue(forKey: id) != nil { counts.record(.canceled) }
            throw RequesterDisconnected()
        }
    }

    func accept() throws {
        try validate()
        Self.pending.removeValue(forKey: id)
    }

    func finish() {
        if Self.pending[id] != nil { try? validate(); Self.pending.removeValue(forKey: id) }
    }
}

@MainActor final class ApprovalCountView: NSView {
    private let label = NSTextField(labelWithString: "")
    private let count = NSTextField(labelWithString: "")

    init(label: String, count: Int) {
        super.init(frame: NSRect(x: 0, y: 0, width: 240, height: 22))
        autoresizingMask = [.width]
        self.label.stringValue = label
        self.label.frame = NSRect(x: 14, y: 2, width: 164, height: 18)
        self.label.autoresizingMask = [.width]
        self.count.frame = NSRect(x: 182, y: 2, width: 44, height: 18)
        self.count.autoresizingMask = [.minXMargin]
        self.count.alignment = .right
        for field in [self.label, self.count] {
            field.font = .menuFont(ofSize: 0)
            field.textColor = .disabledControlTextColor
            addSubview(field)
        }
        update(count)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(_ value: Int) {
        count.stringValue = String(value)
        let width = max(44, count.intrinsicContentSize.width)
        count.frame.origin.x = bounds.width - 14 - width
        count.frame.size.width = width
        label.frame.size.width = count.frame.minX - 18
    }
}
