import AppKit

@MainActor final class MigrationProgressView: NSStackView {
    let status = NSTextField(wrappingLabelWithString: "")
    let count = NSTextField(labelWithString: "")
    let activity = NSProgressIndicator()
    let log = NSTextView()
    private var total = 0
    private var completed = 0

    init() {
        super.init(frame: .zero)
        orientation = .vertical; alignment = .leading; spacing = 12
        activity.style = .bar; activity.isIndeterminate = true
        activity.setAccessibilityLabel("Installation in progress")
        status.maximumNumberOfLines = 3
        count.textColor = .secondaryLabelColor
        log.isEditable = false; log.isSelectable = true
        log.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        log.textContainerInset = NSSize(width: 8, height: 8)
        log.isHorizontallyResizable = false; log.isVerticallyResizable = true
        log.autoresizingMask = [.width]; log.textContainer?.widthTracksTextView = true
        log.setAccessibilityLabel("Installation activity")
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true; scroll.borderType = .bezelBorder
        scroll.documentView = log
        scroll.heightAnchor.constraint(equalToConstant: 190).isActive = true
        for view in [count, activity, status, scroll] {
            addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
    }
    required init?(coder: NSCoder) { nil }

    func begin(count: Int, credentialToolsOnly: Bool = false) {
        total = count; completed = 0; log.string = ""
        activity.isHidden = false; activity.startAnimation(nil)
        updateCount()
        report(credentialToolsOnly ? "Preparing to install protected tools and move their credentials…" : "Checking packages and their dependencies…")
    }
    func report(_ message: String) {
        let message = String(message.prefix(4096))
        guard !message.isEmpty else { return }
        status.stringValue = message
        // Keep long migrations bounded while retaining the most recent activity.
        log.string = String((log.string + (log.string.isEmpty ? "" : "\n") + message).suffix(32768))
        log.scrollToEndOfDocument(nil)
    }
    func completePackages(_ number: Int) {
        completed += number
        updateCount()
        report("Completed \(completed) of \(total) requested packages.")
    }
    private func updateCount() { count.stringValue = "\(completed) of \(total) requested packages completed" }
    func stop() { activity.stopAnimation(nil); activity.isHidden = true }
}
