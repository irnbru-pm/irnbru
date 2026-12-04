import AppKit
import Testing
@testable import IrnBruHelper

@Suite(.serialized) @MainActor struct MenuBarQuitTests {
    @Test func idleQuitStopsImmediately() {
        var stopped = false
        MenuBarQuit.request(interruptions: [], present: { _ in
            Issue.record("An idle quit presented a confirmation")
            return .abort
        }, stop: { stopped = true })
        #expect(stopped)
    }

    @Test func keepRunningPreservesScriptReviewAndExplicitQuitStops() {
        _ = NSApplication.shared
        let review = CallerReview { true }
        let name = "Run Blessed Script · release.sh"
        review.begin(name)
        defer { review.finish() }
        var stops = 0
        for response in [NSApplication.ModalResponse.alertFirstButtonReturn, .abort, .alertSecondButtonReturn] {
            MenuBarQuit.request(interruptions: CallerReview.pendingNames + ["SSH agent"], present: { alert in
                #expect(alert.informativeText.contains(name))
                #expect(alert.informativeText.contains("SSH agent"))
                #expect(alert.buttons.map(\.title) == ["Keep Running", "Quit"])
                #expect(alert.window.defaultButtonCell === alert.buttons.first?.cell)
                return response
            }, stop: { stops += 1 })
            #expect(stops == (response == .alertSecondButtonReturn ? 1 : 0))
            #expect(CallerReview.pendingNames.contains(name))
        }
        review.finish()
        #expect(!CallerReview.pendingNames.contains(name))
    }
}
