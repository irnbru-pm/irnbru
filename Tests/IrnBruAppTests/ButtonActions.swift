import AppKit

extension NSButton {
    // performClick spins an AppKit tracking loop whose deferred stop can
    // terminate Swift Testing before the remaining tests run.
    func clickForTest() {
        guard isEnabled else { return }
        setNextState()
        sendAction(action, to: target)
    }
}
