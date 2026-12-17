import AppKit
import Testing
@testable import IrnBruHelper

@Test @MainActor func grantCountdownKeepsMenuWidth() {
    let title = HelperDelegate.windowTitle("GitHub CLI · @mxcl · Write", remaining: 600)
    for seconds in [300, 120, 111, 100, 99, 54, 11, 10, 9, 1] {
        let updated = HelperDelegate.windowTitle("GitHub CLI · @mxcl · Write", remaining: seconds)
        #expect(updated.string.hasSuffix("\(seconds)s left"))
        #expect(updated.size().width == title.size().width)
    }
}
