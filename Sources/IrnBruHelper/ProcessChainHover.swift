import AppKit
import IrnBruAuthorization
import IrnBruUI

@MainActor final class ProcessChainHover: NSResponder {
    struct Entry {
        let range: NSRange
        let command: () -> String
    }

    private weak var text: NSTextView?
    private let entries: [Entry]
    let popup = NSPopover()
    private var active: NSRect?
    private var pendingClose: Task<Void, Never>?

    init(text: NSTextView, entries: [Entry]) {
        self.text = text
        self.entries = entries
        super.init()
        popup.animates = false
        track(text)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func track(_ view: NSView) {
        view.addTrackingArea(NSTrackingArea(rect: .zero, options: [
            .inVisibleRect, .activeAlways, .mouseEnteredAndExited, .mouseMoved
        ], owner: self))
    }

    static func command(_ process: ProcessExecution, arguments: [String]?) -> String {
        // Never substitute a different process that has inherited this PID.
        let live: [String]?
        do {
            try process.validate()
            let argv = try processCommandLine(process.pid)
            try process.validate()
            live = argv
        } catch { live = nil }
        if let arguments {
            return format([live?.first ?? process.path] + arguments)
        }
        guard let live else { return "Command line unavailable" }
        return format(live)
    }

    static func format(_ argv: [String]) -> String {
        argv.map { word in
            if !word.isEmpty && word.allSatisfy({ $0.isLetter || $0.isNumber || "/._-+:@%=".contains($0) }) {
                return word
            }
            return word.debugDescription
        }.joined(separator: " ")
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseMoved(with event: NSEvent) {
        pendingClose?.cancel()
        pendingClose = nil
        guard let text, let window = text.window, event.window === window else { return }
        update(at: window.convertPoint(toScreen: event.locationInWindow))
    }

    // Use the text view's actual line fragments, including wrapped names and PIDs.
    func update(at point: NSPoint) {
        guard let text, let window = text.window else { return }
        for entry in entries {
            var remaining = entry.range
            while remaining.length > 0 {
                var fragment = NSRange()
                let rect = text.firstRect(forCharacterRange: remaining, actualRange: &fragment)
                if rect.contains(point) {
                    guard active != rect || !popup.isShown else { return }
                    dismiss()
                    active = rect
                    let anchor = text.convert(window.convertFromScreen(rect), from: nil)
                    show(entry.command(), at: anchor, in: text)
                    return
                }
                let next = NSMaxRange(fragment)
                guard next > remaining.location, next < NSMaxRange(remaining) else { break }
                remaining = NSRange(location: next, length: NSMaxRange(remaining) - next)
            }
        }
        scheduleClose()
    }

    private func show(_ command: String, at anchor: NSRect, in text: NSTextView) {
        guard let content = text.window?.contentView else { return }
        let scroll = ApprovalTextScrollView(frame: .zero)
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let label = scroll.text
        label.textContainerInset = NSSize(width: 7, height: 9)
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        label.font = font
        label.string = command
        let width = min(440, ceil((command as NSString).size(withAttributes: [.font: font]).width) + 30)
        let height = ApprovalLayout.textHeight(label, width: width)
        let controller = NSViewController()
        controller.view = scroll
        track(scroll)
        popup.contentViewController = controller

        // Anchor on the card so the arrow can sit below the text view. Leave
        // room for the popover chrome above the vertically centered arrow.
        let step = text.convert(anchor, to: content)
        let below = content.isFlipped ? content.bounds.maxY - step.maxY : step.minY - content.bounds.minY
        let inset: CGFloat = 14
        let visibleHeight = min(height, 220, max(44, 2 * (below - inset - 1)))
        popup.contentSize = NSSize(width: width, height: visibleHeight)
        let offset = min(visibleHeight / 2 + inset, below - 1)
        let y = content.isFlipped ? step.maxY + offset : step.minY - offset
        let position = NSRect(x: step.minX, y: y, width: 1, height: 1)
        popup.show(relativeTo: position, of: content, preferredEdge: .minX)
    }

    override func mouseExited(with event: NSEvent) { scheduleClose() }

    private func scheduleClose() {
        guard active != nil, pendingClose == nil else { return }
        // Allow crossing the popover arrow to scroll or select a long command.
        pendingClose = Task {
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            dismiss()
        }
    }

    func dismiss() {
        pendingClose?.cancel()
        pendingClose = nil
        active = nil
        popup.close()
        popup.contentViewController = nil
    }
}
