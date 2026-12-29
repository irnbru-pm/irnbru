import AppKitTestSupport
import AppKit
import Testing
@testable import IrnBruHelper

// Keep real AppKit layout, visibility and modal loops without taking input
// from the desktop. A nonactivating NSPanel can still steal keyboard focus.
private final class TestPresentation: ApprovalPresentation {
    private weak var focused: NSWindow?
    override var keyWindow: NSWindow? { focused?.isVisible == true ? focused : nil }

    override func show(_ window: NSWindow, takingFocus: Bool) {
        window.orderFrontRegardless()
        if takingFocus { focused = window }
    }

    override func prepareModal(_ window: NSWindow) {
        window.alphaValue = 0
        window.ignoresMouseEvents = true
    }
}

// AppKit posts run-loop stops while tracking clicks and dismissing modal
// panels. Give it a nested loop so a stop cannot exit Swift Testing's
// main executor with a successful status before the suite has finished.
struct AppKitTestLoop: SuiteTrait, TestScoping {
    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        let loop = Loop()
        await loop.start()
        defer { RunLoop.main.perform { MainActor.assumeIsolated { loop.finished = true } } }
        try await function()
    }

    @MainActor private final class Loop {
        var finished = false

        // Suites overlap and share AppKit, so install once for the test process.
        private static let installPresentation: Void = { ApprovalPresentation.shared = TestPresentation() }()

        func start() async {
            startTestApplication()
            _ = Self.installPresentation
            await withCheckedContinuation { ready in
                RunLoop.main.perform {
                    MainActor.assumeIsolated {
                        ready.resume()
                        while !self.finished {
                            CFRunLoopRunInMode(.defaultMode, .greatestFiniteMagnitude, true)
                        }
                    }
                }
            }
        }
    }
}
