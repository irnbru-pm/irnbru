import AppKit
import Testing
@testable import IrnBruApp

@Test @MainActor func onlyLoginItemLaunchSkipsMainWindow() {
    let event = NSAppleEventDescriptor(eventClass: kCoreEventClass, eventID: kAEOpenApplication,
                                       targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
                                       transactionID: AETransactionID(kAnyTransactionID))
    #expect(!AppDelegate.isLoginLaunch(nil))
    #expect(!AppDelegate.isLoginLaunch(event))
    event.setParam(NSAppleEventDescriptor(enumCode: keyAELaunchedAsServiceItem), forKeyword: keyAEPropData)
    #expect(!AppDelegate.isLoginLaunch(event))
    event.setParam(NSAppleEventDescriptor(enumCode: keyAELaunchedAsLogInItem), forKeyword: keyAEPropData)
    #expect(AppDelegate.isLoginLaunch(event))
}
