import AppKitTestSupport
import AppKit
@testable import IrnBruAuthorization
import IrnBruCore
@testable import IrnBruHelper
import Testing

@Test @MainActor func processHoverShowsOnlyThePointedCommand() async throws {
    startTestApplication()
    let window = NSPanel(contentRect: NSRect(x: 510, y: 450, width: 132, height: 140),
                         styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let text = NSTextView(usingTextLayoutManager: true)
    text.isEditable = false
    text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
    text.string = "Process Chain\nportal-sessiond 92260 → zsh 92308"
    window.contentView = text
    window.orderFrontRegardless()
    let source = text.string as NSString
    let long = "zsh -c " + String(repeating: "word ", count: 400)
    let hover = ProcessChainHover(text: text, entries: [
        .init(range: source.range(of: "portal-sessiond 92260")) { "portal-sessiond" },
        .init(range: source.range(of: "zsh 92308")) { long }
    ])
    defer { hover.dismiss(); window.close() }
    func point(_ token: String) -> NSPoint {
        let rect = text.firstRect(forCharacterRange: source.range(of: token), actualRange: nil)
        return NSPoint(x: rect.midX, y: rect.midY)
    }
    let first = point("92260")
    #expect(first.y < point("portal").y)
    hover.update(at: point("→"))
    #expect(!hover.popup.isShown)
    let key = NSApp.keyWindow
    hover.update(at: first)
    let scroll = try #require(hover.popup.contentViewController?.view as? NSScrollView)
    #expect((scroll.documentView as? NSTextView)?.string == "portal-sessiond")
    let frame = try #require(scroll.window?.frame)
    #expect(frame.maxY <= first.y)
    #expect(frame.maxX <= first.x)
    #expect(NSApp.keyWindow === key)
    hover.update(at: point("92308"))
    let next = try #require(hover.popup.contentViewController?.view as? NSScrollView)
    #expect((next.documentView as? NSTextView)?.string == long)
    let longFrame = try #require(next.window?.frame)
    #expect(longFrame.maxX <= point("92308").x)
    #expect(longFrame.maxY <= point("92308").y)
    #expect(next.hasVerticalScroller)
    #expect((next.documentView?.frame.height ?? 0) > next.bounds.height)
    hover.update(at: point("Process"))
    let close = try #require(hover.pendingClose)
    await close.value
    #expect(!hover.popup.isShown)
}

@Test @MainActor func processCommandPreservesArguments() throws {
    let process = try ProcessExecution.capture(getpid())
    let argv = try processCommandLine(process.pid)
    #expect(Array(argv.dropFirst()) == (try processArguments(process.pid)))
    #expect(ProcessChainHover.command(process, arguments: nil) == ProcessChainHover.format(argv))
    #expect(ProcessChainHover.format(["aws", "s3", "two words", "", "a\nb"]) == #"aws s3 "two words" "" "a\nb""#)
}


@Test(arguments: [false, true]) @MainActor func approvalCardTracksTargetAndDismissesCommandOnClose(leftEdge: Bool) throws {
    startTestApplication()
    let target = try ProcessExecution.capture(getpid())
    let args = ["run", String(repeating: "argument ", count: 300), "s3", "ls", "a path"]
    let evidence = ExecutionEvidence(kind: .scriptRunner, target: target, targetCodeHash: Data(),
        ancestors: [], launchers: [], arguments: args, workingDirectory: "/work")
    let summary = ApprovalSummary(id: UUID(), title: "Run Blessed Script?", credential: "/work/release.sh",
        launcher: "Unverified Launcher", classification: "Script execution", details: "",
        remembersApproval: false, canDenyTwoMinutes: false)
    let card = ApprovalCard(summary: summary, evidence: evidence, slot: try #require(ApprovalCard.availableSlot),
                            details: {}, decide: { _ in })
    defer { card.close() }
    let screen = try #require(card.screen ?? NSScreen.main).visibleFrame
    let x = leftEdge ? screen.minX + 8 : screen.maxX - card.frame.width - 8
    card.setFrameTopLeftPoint(NSPoint(x: x, y: screen.maxY - 8))
    card.orderFrontRegardless()
    let layout = try #require(card.contentView?.subviews.first as? NSStackView)
    let box = try #require(layout.arrangedSubviews[1] as? NSBox)
    let overview = try #require(box.contentView?.subviews.first as? NSStackView)
    let scroll = try #require(overview.arrangedSubviews.last as? NSScrollView)
    let chain = try #require(scroll.documentView as? NSTextView)
    let hover = try #require(card.processHover)
    let area = try #require(chain.trackingAreas.first { $0.owner === hover })
    let owner = try #require(area.owner as? NSObject)
    // AppKit dispatches tracking events through NSResponder's Objective-C selectors.
    let moved = #selector(NSResponder.mouseMoved(with:))
    #expect(owner.responds(to: #selector(NSResponder.mouseEntered(with:))))
    #expect(owner.responds(to: #selector(NSResponder.mouseExited(with:))))
    try #require(owner.responds(to: moved))
    let pid = (chain.string as NSString).range(of: String(target.pid), options: .backwards)
    let rect = chain.firstRect(forCharacterRange: pid, actualRange: nil)
    let location = card.convertPoint(fromScreen: NSPoint(x: rect.midX, y: rect.midY))
    let event = try #require(NSEvent.mouseEvent(with: .mouseMoved, location: location, modifierFlags: [],
        timestamp: 0, windowNumber: card.windowNumber, context: nil, eventNumber: 1, clickCount: 0, pressure: 0))
    _ = owner.perform(moved, with: event)
    let popover = try #require(hover.popup.contentViewController?.view as? NSScrollView)
    let command = try #require(popover.documentView as? NSTextView)
    let frame = try #require(popover.window?.frame)
    let actions = try #require(layout.arrangedSubviews.last as? NSStackView)
    let buttons = actions.arrangedSubviews.compactMap { $0 as? NSButton }.filter { !$0.isHidden }
    #expect(buttons.count >= 2)
    for button in buttons {
        let bounds = card.convertToScreen(button.convert(button.bounds, to: nil))
        #expect(!frame.intersects(bounds))
    }
    #expect(command.isSelectable)
    let last = (command.string as NSString).range(of: "a path", options: .backwards)
    command.setSelectedRange(last)
    command.scrollRangeToVisible(last)
    #expect(command.selectedRange() == last)
    #expect(popover.contentView.bounds.minY > 0)
    #expect(frame.maxY <= rect.minY)
    if leftEdge {
        #expect(frame.minX >= rect.maxX)
    } else {
        #expect(frame.maxX <= rect.minX)
    }
    #expect(command.string.hasSuffix(#" s3 ls "a path""#))
    card.close()
    #expect(!hover.popup.isShown)
}
