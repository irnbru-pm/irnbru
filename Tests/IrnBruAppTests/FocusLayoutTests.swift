import AppKit
import SwiftUI
import Testing
import IrnBruCore
@testable import IrnBruApp

@Test @MainActor func associationsAppearOnlyForActiveAppFocus() {
    _ = NSApplication.shared
    let pair = FocusAssociation(appName: "App", appKey: "app", helperName: "Helper", helperKey: "helper")
    func height(_ mode: ApprovalWindowFocus, expanded: Bool) -> CGFloat {
        let settings = ApprovalSettings(focus: mode, associations: [pair], expanded: expanded)
        return NSHostingView(rootView: settings).fittingSize.height
    }
    let collapsed = height(.activeApp, expanded: false)
    #expect(height(.activeApp, expanded: true) > collapsed)
    for mode in [ApprovalWindowFocus.always, .never] {
        #expect(height(mode, expanded: true) < collapsed)
    }
}
