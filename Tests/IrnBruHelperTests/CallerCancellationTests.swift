import AppKit
import LocalAuthentication
import Testing
@testable import IrnBruAuthorization
@testable import IrnBruHelper

extension ApprovalCardTests {
    @MainActor struct CallerCancellationTests {
        private func enqueue(on gate: ToolApprovals, connection: RequestCancellation, pid: Int32 = getpid(),
                             block: ExecutionEvidence.InheritanceBlock? = nil, readKey: String? = nil,
                             windowLauncher: VerifiedLauncher? = nil, arguments: [String] = ["pr", "create"],
                             finish: @escaping (Result<String?, Error>, Bool) -> Void) throws -> UUID {
            _ = NSApplication.shared
            var evidence = ExecutionEvidence(kind: .github, target: try ProcessExecution.capture(pid), targetCodeHash: Data(),
                ancestors: [], launchers: windowLauncher.map { [$0] } ?? [], arguments: arguments, workingDirectory: "/")
            evidence.inheritanceBlock = block
            let request = try CredentialRequest(operation: .use, key: readKey ?? "GH_TOKEN_TEST", credentialRevision: nil, evidence: evidence)
            let script = BlessingService.Context(decision: { _, _ in .ordinaryPolicy }, scoped: false,
                processes: [], revisions: [], validatePending: {}, controllers: [], seals: RequestSeals(), validateControllers: { _ in })
            let scope = try CredentialTool.gh.credentialGate(key: request.key)
            var entry = ToolApprovals.Pending(gate: scope, gitSSHNotice: nil, launchers: evidence.launchers, task: .absent, denialOffered: false,
                request: request, cancellation: connection, machineRevision: gate.currentRevision, policyRevision: gate.policy(for: scope).revision,
                performOAuth: nil, script: script, validateContext: {}, finish: finish)
            if readKey != nil {
                entry.processScope = ProcessDecisions.scope(entry, aws: nil, destinations: [], service: nil,
                                                            redactsRedirects: false, session: nil)
            }
            if let launcher = windowLauncher {
                try #require(request.classification == .mutating)
                var window = ApprovalWindowScope(launcher: launcher, gate: scope, policyRevision: entry.policyRevision,
                    machineRevision: entry.machineRevision, launcherSettingsRevision: nil, task: nil,
                    classification: request.classification, credential: request.key, credentialRevision: nil,
                    awsChain: nil, destinations: [])
                try window.bindOperation(request)
                entry.windowScope = window
            }
            gate.enqueue(entry, notify: {})
            return request.id
        }

        @Test func concurrentGitHubWritesShareWindowReview() throws {
            let gate = ToolApprovals(counts: ApprovalCounts())
            defer { gate.cancelAll() }
            gate.setApprovalPreferences(KeychainDefaults(rememberApprovals: true))
            let launcher = VerifiedLauncher(execution: try ProcessExecution.capture(getppid()), identifier: "app",
                requirement: "app", runtime: .hardened, name: "ChatGPT")
            func write(_ number: String, key: String = "GH_TOKEN_TEST") throws -> UUID {
                try enqueue(on: gate, connection: RequestCancellation(), readKey: key, windowLauncher: launcher,
                            arguments: ["pr", "comment", number]) { _, _ in }
            }
            let first = try write("1")
            let second = try write("2")
            let other = try write("3", key: "GH_TOKEN_OTHER")
            #expect(gate.pendingSummaries.map(\.id) == [first, other])
            gate.closeApprovalWindows()
            #expect(gate.pendingSummaries.map(\.id) == [first, second, other])
        }

        @Test func concurrentMatchingReadsShareOneCardUntilDisconnect() async throws {
            let gate = ToolApprovals(counts: ApprovalCounts())
            defer { gate.cancelAll() }
            gate.setApprovalPreferences(KeychainDefaults(rememberApprovals: true))
            let first = RequestCancellation()
            func read(_ connection: RequestCancellation, key: String = "GH_TOKEN_TEST") throws -> UUID {
                try enqueue(on: gate, connection: connection, block: .multipleIntermediaries(outer: "bash", inner: "Python"),
                            readKey: key) { _, _ in }
            }
            func visible() -> Int { NSApp.windows.compactMap { $0 as? ApprovalCard }.filter(\.isVisible).count }
            let a = try read(first)
            let b = try read(RequestCancellation())
            #expect(visible() == 1)
            #expect(gate.pendingSummaries.map(\.id) == [a])
            await #expect(throws: AuthorizationFailure.self) {
                try await gate.decide(id: b, action: "deny", configuration: nil)
            }
            let other = try read(RequestCancellation(), key: "GH_TOKEN_OTHER")
            #expect(gate.pendingSummaries.map(\.id) == [a, other])
            gate.disconnected(first)
            #expect(gate.pendingSummaries.map(\.id) == [b, other])
            #expect(visible() == 2)
            gate.setApprovalPreferences(KeychainDefaults(rememberApprovals: false))
            let c = try read(RequestCancellation())
            #expect(gate.pendingSummaries.map(\.id) == [b, other, c])
            #expect(visible() == 3)
        }

        @Test func intermediaryDecisionCannotBeInjectedForAnIneligibleRequest() async throws {
            let gate = ToolApprovals(counts: ApprovalCounts())
            defer { gate.cancelAll() }
            let id = try enqueue(on: gate, connection: RequestCancellation()) { _, _ in }
            await #expect(throws: AuthorizationFailure.self) {
                try await gate.decide(id: id, action: "allowIntermediary", configuration: Data("/bin/zsh".utf8))
            }
            #expect(gate.pendingSummaries.map(\.id) == [id])
        }

        @Test func multipleIntermediariesExplainOneTimeApprovalAndRejectPersistentActions() async throws {
            let gate = ToolApprovals(counts: ApprovalCounts())
            defer { gate.cancelAll() }
            let id = try enqueue(on: gate, connection: RequestCancellation(),
                block: .multipleIntermediaries(outer: "zsh", inner: "Python")) { _, _ in }
            let summary = try #require(gate.pendingSummaries.first)
            #expect(summary.primaryAllowAction == "allowOnce")
            #expect(!summary.offersWindowChoice)
            #expect(summary.intermediaryWarning == nil)
            let card = try #require(NSApp.windows.compactMap { $0 as? ApprovalCard }.first { $0.isVisible })
            func descendants(_ view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap(descendants) }
            let children = descendants(try #require(card.contentView))
            let body = try #require(children.compactMap { $0 as? NSTextView }.first { $0.string.contains("zsh → Python") })
            #expect(body.string.contains("only one intermediary"))
            #expect(body.string.contains("even if both are approved"))
            let titles = children.compactMap { $0 as? NSButton }.filter { !$0.isHidden }.map(\.title)
            #expect(titles.contains("Deny"))
            #expect(titles.filter { $0.contains("Allow") } == ["Allow Once"])
            for action in ["allowTimed", "allowIntermediary", "configureAndAllow"] {
                await #expect(throws: AuthorizationFailure.self) {
                    try await gate.decide(id: id, action: action, configuration: nil)
                }
                #expect(gate.pendingSummaries.map(\.id) == [id])
            }
        }

        @Test func menuQuitKeepsOrStopsThePendingGate() throws {
            let gate = ToolApprovals(counts: ApprovalCounts())
            defer { gate.cancelAll() }
            var replies = 0
            _ = try enqueue(on: gate, connection: RequestCancellation()) { result, human in
                #expect(throws: (any Error).self) { try result.get() }
                #expect(!human)
                replies += 1
            }
            let stop = { gate.cancelAll() }
            MenuBarQuit.request(interruptions: gate.quitInterruptions, present: { alert in
                #expect(alert.informativeText.contains("GitHub CLI approval"))
                return .alertFirstButtonReturn
            }, stop: stop)
            #expect(replies == 0 && gate.quitInterruptions.count == 1)
            MenuBarQuit.request(interruptions: gate.quitInterruptions, present: { _ in .alertSecondButtonReturn }, stop: stop)
            #expect(replies == 1 && gate.quitInterruptions.isEmpty)
        }

        @Test func disconnectLeavesSiblingConnectionFromSameProcessPending() async throws {
            let counts = ApprovalCounts(), first = RequestCancellation(), second = RequestCancellation()
            let gate = ToolApprovals(counts: counts)
            defer { gate.cancelAll() }
            var firstReplies = 0, secondReplies = 0
            let canceled = try enqueue(on: gate, connection: first) { result, human in
                #expect(throws: (any Error).self) { try result.get() }
                #expect(!human)
                firstReplies += 1
            }
            let sibling = try enqueue(on: gate, connection: second) { _, human in
                #expect(human)
                secondReplies += 1
            }
            gate.disconnected(first)
            gate.disconnected(first)
            await #expect(throws: (any Error).self) { try await gate.decide(id: canceled, action: "allowOnce", configuration: nil) }
            #expect(firstReplies == 1 && secondReplies == 0)
            #expect(counts.canceled == 1)
            await #expect(throws: (any Error).self) { try await gate.decide(id: sibling, action: "deny", configuration: nil) }
            gate.disconnected(second)
            #expect(secondReplies == 1 && counts.canceled == 1)
        }

        @Test func configurationSheetSurvivesCancellationWithoutRetainingApproval() async throws {
            let counts = ApprovalCounts(), connection = RequestCancellation()
            let gate = ToolApprovals(counts: counts)
            defer { gate.cancelAll() }
            _ = NSApplication.shared
            let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
            let id = try enqueue(on: gate, connection: connection) { _, _ in }
            let card = try #require(NSApp.windows.compactMap { $0 as? ApprovalCard }.first { !existing.contains(ObjectIdentifier($0)) })
            let sheet = NSPanel()
            card.beginSheet(sheet, completionHandler: nil)
            gate.disconnected(connection)
            #expect(card.attachedSheet === sheet)
            await #expect(throws: (any Error).self) { try await gate.decide(id: id, action: "allow", configuration: nil) }
            #expect(counts.canceled == 1 && counts.manualApprovals == 0)
            card.endSheet(sheet)
        }

        @Test func disconnectDuringAuthenticationInvalidatesClaimedDecision() async throws {
            let counts = ApprovalCounts(), connection = RequestCancellation()
            let gate = ToolApprovals(counts: counts)
            defer { gate.cancelAll() }
            var replies = 0
            let id = try enqueue(on: gate, connection: connection) { result, _ in
                #expect(throws: RequesterDisconnected.self) { try result.get() }
                replies += 1
            }
            gate.machineAuthentication = { prompt, action in
                let prompt = try #require(prompt)
                #expect(action == "Allow Once")
                let context = LAContext()
                try prompt.begin(context, action: action)
                defer { prompt.end() }
                gate.disconnected(connection)
                var failure: NSError?
                let available = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &failure)
                #expect(!available)
                #expect(failure?.code == LAError.invalidContext.rawValue)
                #expect(replies == 1 && counts.canceled == 1)
            }
            await #expect(throws: RequesterDisconnected.self) { try await gate.decide(id: id, action: "allowOnce", configuration: nil) }
            gate.machineAuthentication = nil
            gate.disconnected(connection)
            #expect(replies == 1 && counts.canceled == 1 && counts.manualApprovals == 0)
        }

        @Test func processExitRemovesPendingRequestWithoutDisconnectNotification() async throws {
            let child = Process()
            child.executableURL = URL(fileURLWithPath: "/bin/sleep")
            child.arguments = ["30"]
            try child.run()
            defer { if child.isRunning { child.terminate() } }
            let counts = ApprovalCounts(), connection = RequestCancellation()
            let gate = ToolApprovals(counts: counts)
            defer { gate.cancelAll() }
            var replies = 0
            let id = try enqueue(on: gate, connection: connection, pid: child.processIdentifier) { result, _ in
                #expect(throws: (any Error).self) { try result.get() }
                replies += 1
            }
            var siblingReplies = 0
            let sibling = try enqueue(on: gate, connection: RequestCancellation()) { _, _ in siblingReplies += 1 }
            child.terminate()
            child.waitUntilExit()
            let deadline = ContinuousClock.now + .seconds(5)
            while replies == 0 && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
            #expect(replies == 1 && siblingReplies == 0 && counts.canceled == 1)
            await #expect(throws: (any Error).self) { try await gate.decide(id: sibling, action: "deny", configuration: nil) }
            #expect(siblingReplies == 1)
            gate.disconnected(connection)
            await #expect(throws: (any Error).self) { try await gate.decide(id: id, action: "allowOnce", configuration: nil) }
            #expect(counts.canceled == 1)
        }
    }
}
