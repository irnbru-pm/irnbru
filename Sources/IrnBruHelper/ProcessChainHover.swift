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
    private(set) var pendingClose: Task<Void, Never>?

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
                    show(entry.command(), below: rect, in: window)
                    return
                }
                let next = NSMaxRange(fragment)
                guard next > remaining.location, next < NSMaxRange(remaining) else { break }
                remaining = NSRange(location: next, length: NSMaxRange(remaining) - next)
            }
        }
        scheduleClose()
    }

    private func show(_ command: String, below line: NSRect, in window: NSWindow) {
        guard let content = window.contentView, let screen = window.screen else { return }
        let card = window.convertToScreen(content.convert(content.bounds, to: nil))
        let left = card.minX - screen.visibleFrame.minX
        let right = screen.visibleFrame.maxX - card.maxX
        // Reserve space for the system popover border and arrow.
        let chrome: CGFloat = 32
        let available = max(left, right) - chrome
        let scroll = ApprovalTextScrollView(frame: .zero)
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let label = scroll.text
        label.textContainerInset = NSSize(width: 7, height: 9)
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        label.font = font
        label.string = command
        let naturalWidth = ceil((command as NSString).size(withAttributes: [.font: font]).width) + 30
        let width = min(440, max(100, available), naturalWidth)
        let height = ApprovalLayout.textHeight(label, width: width)
        let controller = NSViewController()
        controller.view = scroll
        track(scroll)
        popup.contentViewController = controller

        // If neither side can fit even a narrow command, stay above the footer.
        if width > available, let text {
            popup.contentSize = NSSize(width: width, height: min(height, 220))
            let anchor = text.convert(window.convertFromScreen(line), from: nil)
            popup.show(relativeTo: anchor, of: text, preferredEdge: .minY)
            return
        }

        // A side arrow is vertically centered. Keep its tip inside the card
        // and let long commands scroll instead of extending above the line.
        let below = line.minY - card.minY
        let visibleHeight = min(220, height, max(44, 2 * (below - 15)))
        popup.contentSize = NSSize(width: width, height: visibleHeight)
        let y = max(card.minY + 1, line.minY - visibleHeight / 2 - 14)
        let strip = NSRect(x: card.minX, y: y, width: card.width, height: 1)
        let anchor = content.convert(window.convertFromScreen(strip), from: nil)
        let edge: NSRectEdge = left >= width + chrome ? .minX : .maxX
        popup.show(relativeTo: anchor, of: content, preferredEdge: edge)
    }

    override func mouseExited(with event: NSEvent) { scheduleClose() }

    private func scheduleClose() {
        guard active != nil, pendingClose == nil else { return }
        // Allow crossing the popover arrow to scroll or select a long command.
        let deadline = ContinuousClock.now + .milliseconds(200)
        pendingClose = Task {
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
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
