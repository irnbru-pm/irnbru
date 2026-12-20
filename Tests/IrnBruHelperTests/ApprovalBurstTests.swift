import AppKit
@testable import IrnBruAuthorization
@testable import IrnBruHelper
import Testing

// Run alone so other panels don't consume the three shared slots. This
// measures AppKit dispatch and dismissal, excluding XPC and credential use.
@Suite(AppKitTestLoop()) @MainActor struct ApprovalBurstTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_APPROVAL_BURST"] == "1"))
    func githubApprovalBurst() async throws {
        _ = NSApplication.shared
        let target = try ProcessExecution.capture(getpid())
        var cards = [ApprovalCard]()
        defer { cards.forEach { $0.close() } }
        var decisions = [Int]()
        func cpu() -> Double { Double(clock()) / Double(CLOCKS_PER_SEC) }
        func idle() async throws -> Double {
            let start = cpu()
            try await Task.sleep(for: .seconds(1))
            return cpu() - start
        }
        let before = try await idle()
        let start = cpu()
        let began = ContinuousClock.now
        var durations = [Duration]()
        let count = 30
        var queued = 0
        for index in 0..<count {
            while queued < count, let slot = ApprovalCard.availableSlot {
                let number = queued
                let evidence = ExecutionEvidence(kind: .github, target: target, targetCodeHash: Data(),
                    ancestors: [], launchers: [], arguments: ["issue", "view", String(number + 1)], workingDirectory: "/")
                let summary = ApprovalSummary(id: UUID(), title: "Allow GitHub credential use?", credential: "fixture",
                    launcher: "Test launcher", classification: "Read Only", details: "",
                    remembersApproval: false, canDenyTwoMinutes: false)
                let card = ApprovalCard(summary: summary, evidence: evidence, slot: slot, details: {}) { action in
                    if action == "allowOnce" { decisions.append(number) }
                }
                cards.append(card)
                card.orderFrontRegardless()
                queued += 1
            }
            let card = try #require(cards.first)
            let layout = try #require(card.contentView?.subviews.first as? NSStackView)
            let buttons = layout.arrangedSubviews.compactMap { $0 as? NSStackView }.flatMap(\.arrangedSubviews)
            let button = try #require(buttons.compactMap { $0 as? NSButton }.first { $0.title == "Allow Once" })
            try #require(card.isVisible && button.isEnabled)
            let click = ContinuousClock.now
            button.sendAction(button.action, to: button.target)
            try #require(decisions.last == index)
            card.close()
            durations.append(ContinuousClock.now - click)
            #expect(!card.isVisible)
            cards.removeFirst()
            await Task.yield()
        }
        let elapsed = ContinuousClock.now - began
        let spent = cpu() - start
        let after = try await idle()
        #expect(decisions == Array(0..<count))
        print("Approval panels: \(count), elapsed \(elapsed), CPU seconds before/during/after \(before)/\(spent)/\(after)")
        print("Dispatch through close: \(durations)")
    }
}
