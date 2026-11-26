import AppKit
@testable import IrnBruAuthorization
@testable import IrnBruHelper
import Testing

@Test @MainActor func scriptApprovalCardShowsTheCallerAndRoutesConfigureGate() throws {
    _ = NSApplication.shared
    let target = try ProcessExecution.capture(getpid())
    let evidence = ExecutionEvidence(kind: .scriptRunner, target: target, targetCodeHash: Data(),
        ancestors: [], launchers: [], arguments: [], workingDirectory: "/work")
    var summary = ApprovalSummary(id: UUID(), title: "Run Irn Script?", credential: "/work/release.sh",
        launcher: "Unverified Launcher", classification: "Script execution", details: "",
        remembersApproval: false, canDenyTwoMinutes: false)
    summary.approvalReason = "Allow this invocation."
    let slot = try #require(ApprovalCard.availableSlot)
    var configured = false
    let card = ApprovalCard(summary: summary, evidence: evidence, slot: slot, allowTitle: "Allow Once",
                            canConfigure: true, details: {}, decide: { _ in })
    defer { card.close() }
    card.configure = { _ in configured = true }

    let layout = try #require(card.contentView?.subviews.first as? NSStackView)
    let scroll = try #require(layout.arrangedSubviews.compactMap { $0 as? NSScrollView }.first)
    let chain = try #require(scroll.documentView as? NSTextView)
    #expect(chain.string.contains("Allow this invocation."))
    #expect(chain.string.contains("Process chain"))
    #expect(chain.string.contains(String(target.pid)))
    #expect(ApprovalCard.callerDetails(evidence, launcher: nil).contains("Working directory: /work"))
    let actions = try #require(layout.arrangedSubviews.last as? NSStackView)
    let buttonTitles = actions.arrangedSubviews.compactMap { ($0 as? NSButton)?.title }
    #expect(buttonTitles.contains("Allow Once"))
    let more = try #require(actions.arrangedSubviews.compactMap { $0 as? NSPopUpButton }.first)
    #expect(more.itemTitles.contains("Configure Gate…"))
    more.selectItem(withTitle: "Configure Gate…")
    more.sendAction(more.action, to: more.target)
    #expect(configured)
}

@Test @MainActor func libraryValidationCardExplainsAndRoutesBothChoices() throws {
    _ = NSApplication.shared
    let target = try ProcessExecution.capture(getpid())
    let evidence = ExecutionEvidence(kind: .github, target: target, targetCodeHash: Data(),
        ancestors: [], launchers: [], arguments: [], workingDirectory: "/work")
    for eligible in [true, false] {
        var summary = ApprovalSummary(id: UUID(), title: "Allow GitHub credential use?", credential: "work",
            launcher: "claude", classification: "Read Only", details: "", remembersApproval: eligible, canDenyTwoMinutes: false)
        summary.launcherRuntime = .hardenedAllowingLibraryValidationDisabled
        var decisions: [String] = []
        let slot = try #require(ApprovalCard.availableSlot)
        let card = ApprovalCard(summary: summary, evidence: evidence, slot: slot, details: {}, decide: { decisions.append($0) })
        defer { card.close() }
        let layout = try #require(card.contentView?.subviews.first as? NSStackView)
        let scroll = try #require(layout.arrangedSubviews.compactMap { $0 as? NSScrollView }.first)
        let text = try #require(scroll.documentView as? NSTextView)
        #expect(text.string.contains("claude has library validation disabled"))
        #expect(text.string.contains("Code loaded into this process"))
        let buttons = layout.arrangedSubviews.compactMap { $0 as? NSStackView }
            .flatMap(\.arrangedSubviews).compactMap { $0 as? NSButton }
        let once = try #require(buttons.first { $0.title == "Allow once" })
        once.sendAction(once.action, to: once.target)
        #expect(decisions == ["allowOnce"])
        let timed = buttons.first { $0.title == "Allow for 2 minutes" }
        #expect((timed != nil) == eligible)
        if let timed {
            timed.sendAction(timed.action, to: timed.target)
            #expect(decisions == ["allowOnce", "allowTwoMinutes"])
        }
    }
}

@Test @MainActor func ordinarySSHCardExplainsBundledGitAndGlobalSwitch() throws {
    let fork = "/Applications/Fork.app/Contents"
    let chain = [fork + "/Resources/git-instance/bin/git", fork + "/MacOS/Fork"]
    let message = try #require(SSHService.ordinaryGitNotice(ancestorPaths: chain, integrationEnabled: false))
    #expect(message.contains("Fork is using its bundled Git"))
    #expect(message.contains("/usr/bin/git"))
    #expect(message.contains("Turn on"))
    let enabled = try #require(SSHService.ordinaryGitNotice(ancestorPaths: chain, integrationEnabled: true))
    #expect(!enabled.contains("Turn on"))
    #expect(SSHService.ordinaryGitNotice(ancestorPaths: ["/bin/zsh"], integrationEnabled: false) == nil)
}
