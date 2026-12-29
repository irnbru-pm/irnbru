import AppKitTestSupport
import AppKit
import SwiftUI
import Testing
import IrnBruCore
@testable import IrnBruApp

@Test @MainActor func associationsAppearOnlyForActiveAppFocus() {
    startTestApplication()
    let pair = FocusAssociation(appName: "App", appKey: "app", helperName: "Helper", source: .bundledHelper("helper"))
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

@Test func focusAssociationTeamWarnings() {
    let portal = #"identifier "dev.mxcl.portal.terminal" and certificate leaf[subject.OU] = ZU76A67LGU"#
    let stargate = #"identifier "dev.mxcl.stargate" and certificate leaf[subject.OU] = "ZU76A67LGU""#
    let rex = #"identifier "com.superlogical.rex" and certificate leaf[subject.OU] = AG92C3PT77"#
    #expect(TeamComparison.compare(portal, rex) == .different)
    #expect(TeamComparison.compare(stargate, rex) == .different)
    #expect(TeamComparison.compare(portal, stargate) == .same)
    #expect(TeamComparison.compare(portal, "unknown") == .unavailable)
    #expect(TeamComparison.compare("unknown", "unknown") == .unavailable)
}
