import AppKit
import Testing
@testable import IrnBruAuthorization
@testable import IrnBruHelper

extension ApprovalCardTests {
    @MainActor struct GPGSigningReviewTests {
        let first = GPGSigningReview.Key(slot: 1, revision: UUID(), fingerprint: String(repeating: "A", count: 40))
        let second = GPGSigningReview.Key(slot: 2, revision: UUID(), fingerprint: String(repeating: "B", count: 40))

        func fixture(explicit: Bool = false, single: Bool = false) throws -> ToolApprovals.Pending {
            var config = GPGConfiguration()
            config.keyCount = single ? 1 : 2
            for slot in config.keySlots { try config.rename(slot: slot, to: "Work") }
            let initial = explicit ? second : first
            let review = try GPGSigningReview(configuration: config, initial: initial, available: [first, second],
                requested: explicit ? initial.fingerprint : nil, usesDefault: !explicit)
            let process = try ProcessExecution.capture(getpid())
            let launcher = VerifiedLauncher(execution: process, identifier: "test", requirement: "test", runtime: .hardened, name: "Test")
            let evidence = ExecutionEvidence(kind: .gpg, target: process, targetCodeHash: Data(), ancestors: [],
                launchers: [launcher], arguments: ["-bsau", explicit ? initial.fingerprint : "User <user@example.com>"], workingDirectory: "/")
            let request = try CredentialRequest(operation: .use, key: initial.account, credentialRevision: initial.revision,
                evidence: evidence, tool: .gpg, sshContext: "SHA256: fixture")
            let scope = ApprovalWindowScope(launcher: launcher, gate: "gpg", policyRevision: UUID(), machineRevision: nil,
                launcherSettingsRevision: nil, task: nil, classification: .localWrite, credential: request.key,
                credentialRevision: request.credentialRevision, awsChain: nil, destinations: [])
            let script = BlessingService.Context(decision: { _, _ in .ordinaryPolicy }, scoped: false, processes: [],
                revisions: [], validatePending: {}, controllers: [], seals: RequestSeals(), validateControllers: { _ in })
            return ToolApprovals.Pending(gate: "gpg", gitSSHNotice: nil, launchers: [launcher], task: .absent,
                denialOffered: false, windowScope: scope, signingReview: review, request: request,
                cancellation: RequestCancellation(), machineRevision: nil, policyRevision: scope.policyRevision,
                performOAuth: nil, script: script, validateContext: {}, finish: { _, _ in })
        }

        func revision(_ account: String) -> UUID? {
            [first.account: first.revision, second.account: second.revision][account]
        }

        @Test func singleAndExplicitKeysAreFixed() throws {
            for explicit in [false, true] {
                var entry = try fixture(explicit: explicit, single: !explicit)
                let review = try #require(entry.signingReview)
                #expect(review.choices.isEmpty)
                #expect(review.name.contains("requested by Git") == explicit)
                #expect(throws: AuthorizationFailure.self) {
                    try entry.selectSigningKey(explicit ? 1 : 2, revision: revision)
                }
                #expect(review.selected == (explicit ? second : first))
            }
        }

        @Test func selectedKeyBindsRequestAndWindow() throws {
            var entry = try fixture()
            let original = entry.request
            let previous = try #require(entry.windowScope)
            try entry.selectSigningKey(2, revision: revision)
            #expect(entry.request.id != original.id)
            #expect(entry.request.evidence == original.evidence)
            #expect(entry.request.context == original.context)
            #expect(entry.request.key == second.account)
            #expect(entry.request.credentialRevision == second.revision)
            #expect(entry.signingReview?.selected == second)
            let selected = try #require(entry.windowScope)
            var expected = previous
            expected.credential = second.account
            expected.credentialRevision = second.revision
            #expect(selected == expected)
            var windows = ApprovalWindows()
            windows.open(selected, title: try #require(entry.signingKeyName))
            #expect(windows.allows(selected))
            #expect(!windows.allows(previous))
            expected.credentialRevision = UUID()
            #expect(!windows.allows(expected))
            #expect(windows.summaries().first?.name.contains("BBBBBBBBBBBB") == true)
        }

        @Test func changedKeyCannotBeSelectedOrReleased() throws {
            for replacement in [nil, UUID()] as [UUID?] {
                var entry = try fixture()
                #expect(throws: AuthorizationFailure.self) {
                    try entry.selectSigningKey(2) { $0 == second.account ? replacement : revision($0) }
                }
                #expect(entry.request.key == first.account)
                try entry.selectSigningKey(2, revision: revision)
                #expect(throws: AuthorizationFailure.self) {
                    try AuthorizationTransaction.fulfill(request: entry.request, cancellation: entry.cancellation,
                        expectedPolicyRevision: entry.policyRevision, currentPolicyRevision: { entry.policyRevision },
                        currentCredentialRevision: { replacement }, validateExecution: {},
                        perform: { Issue.record("Released a changed signing key") })
                }
            }
        }

        @Test func switchingKeysRetiresThePreviousDecision() async throws {
            _ = NSApplication.shared
            let gate = ToolApprovals(tool: .gpg, counts: ApprovalCounts())
            defer { gate.cancelAll() }
            let entry = try fixture()
            gate.enqueue(entry, notify: {})
            let previous = try #require(gate.pendingSummaries.first)
            try gate.changeSigningKey(id: previous.id, slot: 2, revision: revision)
            let replacement = try #require(gate.pendingSummaries.first)
            #expect(previous.id != replacement.id)
            #expect(replacement.signingSlot == 2)
            await #expect(throws: AuthorizationFailure.self) {
                try await gate.decide(id: previous.id, action: "allowTimed", configuration: nil)
            }
            #expect(gate.pendingSummaries == [replacement])
            await #expect(throws: AuthorizationFailure.self) {
                try await gate.decide(id: replacement.id, action: "deny", configuration: nil)
            }
            #expect(gate.pendingSummaries.isEmpty)
            let event = try #require(gate.historyEvents.first { $0.id == replacement.id })
            #expect(event.operation.contains("BBBBBBBBBBBB"))
            #expect(!event.operation.contains("AAAAAAAAAAAA"))
        }

        @Test func pickerShowsDuplicateNamesAndUpdatesTheScopeNotice() throws {
            _ = NSApplication.shared
            let gate = ToolApprovals(tool: .gpg)
            defer { gate.cancelAll() }
            var entry = try fixture()
            let summary = gate.summary(entry)
            let keys = try #require(summary.signingKeys)
            #expect(keys.map(\.slot) == [1, 2])
            #expect(keys[0].label.contains("AAAAAAAAAAAA") && keys[1].label.contains("BBBBBBBBBBBB"))
            #expect(summary.signingSlot == 1)
            let data = try JSONEncoder().encode(summary)
            #expect(try JSONDecoder().decode(ApprovalSummary.self, from: data) == summary)
            var actions = [String]()
            let card = ApprovalCard(summary: summary, evidence: entry.request.evidence, slot: try #require(ApprovalCard.availableSlot),
                details: {}, decide: { actions.append($0) })
            defer { card.close() }
            func picker(in view: NSView) -> NSPopUpButton? {
                if let button = view as? NSPopUpButton, button.itemTitles == keys.map(\.label) { return button }
                return view.subviews.lazy.compactMap { picker(in: $0) }.first
            }
            let content = try #require(card.contentView)
            let button = try #require(picker(in: content))
            #expect(button.selectedTag() == 1)
            button.selectItem(withTag: 2)
            button.sendAction(button.action, to: button.target)
            #expect(actions == [keys[1].action])
            try entry.selectSigningKey(2, revision: revision)
            let updated = gate.summary(entry)
            #expect(updated.signingSlot == 2)
            #expect(updated.windowNotice?.contains(keys[1].label) == true)
            #expect(!updated.details.contains(keys[0].label))
        }
    }
}
