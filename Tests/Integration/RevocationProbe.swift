// Disposable guest only. Build and launch instructions are in Docs/Planning/vault-rc1.md.
import AppKit
@testable import IrnBruHelper
@testable import IrnBruAuthorization

@main @MainActor enum RevocationProbe {
    static func main() async {
        if CommandLine.arguments.dropFirst() == ["--disposable-guest", "--railway-ui"] {
            runRailwayUI()
            return
        }
        do { try await run(); print("ALL PASSED"); exit(0) }
        catch { print("FAIL", error); exit(1) }
    }

    static func run() async throws {
        if CommandLine.arguments.dropFirst() == ["--disposable-guest", "--renewal"] {
            _ = NSApplication.shared
            try requireGuest()
            for tool: CredentialTool in [.railway, .doctl, .gcloud, .cf, .vercel, .hog, .firebase, .az, .fly] {
                try await internalRenewal(tool)
            }
            return
        }
        if CommandLine.arguments.dropFirst() == ["--disposable-guest", "--session-xpc"] {
            _ = NSApplication.shared
            try requireGuest()
            var failed = false
            for tool: CredentialTool in [.doctl, .railway, .supabase, .cf, .gcloud, .vercel] {
                do { try await sessionAuthXPC(tool) }
                catch { print(tool.rawValue, error); failed = true }
            }
            try check(!failed, "Session XPC checks failed")
            return
        }
        if CommandLine.arguments.dropFirst() == ["--disposable-guest", "--session-auth"] {
            _ = NSApplication.shared
            try requireGuest()
            for tool: CredentialTool in [.doctl, .gcloud, .cf, .railway, .supabase, .vercel] {
                try await sessionAuthentication(tool)
            }
            return
        }
        if CommandLine.arguments.dropFirst() == ["--disposable-guest", "--gh-auth"] {
            _ = NSApplication.shared
            try await githubAuth()
            return
        }
        if CommandLine.arguments.count == 4, Array(CommandLine.arguments[1...2]) == ["--disposable-guest", "--isotope-update"] {
            _ = NSApplication.shared
            try await isotopeUpdate(CommandLine.arguments[3])
            return
        }
        if CommandLine.arguments.dropFirst() == ["--disposable-guest", "--install-railway"] {
            try installRailway()
            return
        }
        if CommandLine.arguments.dropFirst() == ["--disposable-guest", "--gpg"] {
            _ = NSApplication.shared
            try await gpgPermissions()
            return
        }
        if CommandLine.arguments.dropFirst() == ["--disposable-guest", "--ssh"] {
            _ = NSApplication.shared
            try await sshPermissions()
            return
        }
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--disposable-guest",
           let tool = [CredentialTool.az, .firebase, .vercel, .cf].first(where: { "--" + $0.rawValue == CommandLine.arguments[2] }) {
            _ = NSApplication.shared
            try await sharedLoginProbe(tool)
            return
        }
        if CommandLine.arguments.dropFirst() == ["--disposable-guest", "--keyring"] {
            _ = NSApplication.shared
            let store = VaultStore.CredentialService.keyring.store
            try check(try store.names().isEmpty && VaultStore().names().isEmpty, "Use an empty disposable guest")
            let gate = ToolApprovals(tool: .keyring)
            try BlessingService.shared.start(authentication: gate)
            defer { BlessingService.shared.stop(); gate.cancelAll() }
            let key = "fixture/account"
            try store.write(JSONEncoder().encode(CredentialValue(value: "synthetic")), account: key)
            defer { try? store.delete(key) }
            let path = FileManager.default.currentDirectoryPath + "/Keyring.app/Contents/MacOS/keyring"
            try await savedRules(path, key: key, session: .keyring)
            return
        }
        if CommandLine.arguments.dropFirst() == ["--disposable-guest", "--supabase"] {
            _ = NSApplication.shared
            let store = VaultStore(service: "dev.mxcl.irnbru.supabase-sessions")
            try check(try store.names().isEmpty && VaultStore().names().isEmpty, "Use an empty disposable guest")
            let gate = ToolApprovals(tool: .supabase)
            try BlessingService.shared.start(authentication: gate)
            defer { BlessingService.shared.stop(); gate.cancelAll() }
            let key = try CloudSessionContext(profile: "supabase").key(for: .supabase)
            let other = try CloudSessionContext(profile: "work").key(for: .supabase)
            try store.write(Data(#"{"token":"synthetic"}"#.utf8), account: key)
            defer { try? store.delete(key) }
            try store.write(Data(#"{"token":"other"}"#.utf8), account: other)
            defer { try? store.delete(other) }
            let path = FileManager.default.currentDirectoryPath + "/Supabase.app/Contents/MacOS/supabase"
            try await savedRules(path, key: key, session: .supabase)
            try await sessionWindow(path, tool: .supabase, key: key, store: store)
            return
        }
        if CommandLine.arguments.dropFirst() == ["--disposable-guest", "--railway"] {
            _ = NSApplication.shared
            let store = VaultStore(service: "dev.mxcl.irnbru.railway-sessions")
            try check(try store.names().isEmpty && VaultStore().names().isEmpty, "Use an empty disposable guest")
            let gate = ToolApprovals(tool: .railway)
            try BlessingService.shared.start(authentication: gate)
            defer { BlessingService.shared.stop(); gate.cancelAll() }
            let key = try CloudSessionContext(profile: "default").key(for: .railway)
            try store.write(Data(#"{"token":"synthetic"}"#.utf8), account: key)
            defer { try? store.delete(key) }
            let path = FileManager.default.currentDirectoryPath + "/Railway.app/Contents/MacOS/railway"
            try await savedRules(path, key: key, session: .railway)
            try await sessionWindow(path, tool: .railway, key: key, store: store)
            return
        }
        if CommandLine.arguments.dropFirst() == ["--disposable-guest", "--fly"] {
            _ = NSApplication.shared
            let store = VaultStore(service: "dev.mxcl.irnbru.fly-tokens")
            try check(try store.names().isEmpty && VaultStore().names().isEmpty, "Use an empty disposable guest")
            let gate = ToolApprovals(tool: .fly)
            try BlessingService.shared.start(authentication: gate)
            defer { BlessingService.shared.stop(); gate.cancelAll() }
            let key = FlyContext(app: nil, command: nil).key
            try store.write(Data("synthetic".utf8), account: key)
            defer { try? store.delete(key) }
            let path = FileManager.default.currentDirectoryPath + "/Fly.app/Contents/MacOS/fly"
            try await savedRules(path, key: key, session: .fly)
            try await sessionWindow(path, tool: .fly, key: key, store: store)
            return
        }
        if CommandLine.arguments.dropFirst() == ["--disposable-guest", "--doctl"] {
            _ = NSApplication.shared
            let store = VaultStore(service: "dev.mxcl.irnbru.doctl-sessions")
            try check(try store.names().isEmpty && VaultStore().names().isEmpty, "Use an empty disposable guest")
            let gate = ToolApprovals(tool: .doctl)
            try BlessingService.shared.start(authentication: gate)
            defer { BlessingService.shared.stop(); gate.cancelAll() }
            let context = CloudSessionContext(profile: "work")
            let key = try context.key(for: .doctl)
            let other = try CloudSessionContext(profile: "personal").key(for: .doctl)
            try store.write(Data(#"{"access_token":"synthetic"}"#.utf8), account: key)
            defer { try? store.delete(key) }
            try store.write(Data(#"{"access_token":"other"}"#.utf8), account: other)
            defer { try? store.delete(other) }
            let path = FileManager.default.currentDirectoryPath + "/Doctl.app/Contents/MacOS/doctl"
            try await savedRules(path, key: key, doctl: context)
            try await sessionWindow(path, tool: .doctl, key: key, store: store)
            return
        }
        if CommandLine.arguments.dropFirst() == ["--disposable-guest", "--gcloud"] {
            _ = NSApplication.shared
            let store = VaultStore(service: "dev.mxcl.irnbru.gcloud-oauth")
            try check(try store.names().isEmpty && VaultStore().names().isEmpty, "Use an empty disposable guest")
            let gate = ToolApprovals(tool: .gcloud)
            try BlessingService.shared.start(authentication: gate)
            defer { BlessingService.shared.stop(); gate.cancelAll() }
            let context = try googleContext()
            let key = GcloudContext.key(for: context.account)
            let value = #"{"type":"authorized_user","client_id":"fixture","client_secret":"synthetic","refresh_token":"fixture","universe_domain":"googleapis.com","token_uri":"https://oauth2.googleapis.com/token","revoke_uri":"https://oauth2.googleapis.com/revoke"}"#
            try GcloudContext.validateCredential(value)
            try store.write(Data(value.utf8), account: key)
            defer { try? store.delete(key) }
            let other = GcloudContext.key(for: "b@example.invalid")
            let second = value.replacingOccurrences(of: "fixture", with: "second")
            try GcloudContext.validateCredential(second)
            try store.write(Data(second.utf8), account: other)
            defer { try? store.delete(other) }
            let path = FileManager.default.currentDirectoryPath + "/Gcloud.app/Contents/MacOS/gcloud"
            try await savedRules(path, key: key, google: context)
            try await sessionWindow(path, tool: .gcloud, key: key, store: store)
            return
        }
        let aws = CommandLine.arguments.dropFirst() == ["--disposable-guest", "--aws"]
        try check(aws || CommandLine.arguments.dropFirst() == ["--disposable-guest"], "Use an isolated guest")
        _ = NSApplication.shared
        let store = VaultStore()
        if aws {
            try check(try store.names().isEmpty, "Use an empty disposable guest")
            let gate = ToolApprovals(tool: .aws)
            try BlessingService.shared.start(authentication: gate)
            defer { BlessingService.shared.stop(); gate.cancelAll() }
            let source = try AWSProfiles.key("source")
            try store.write(JSONEncoder().encode(CredentialValue(value: "synthetic")), account: source)
            defer { try? store.delete(source) }
            let chain = try AWSProfileChain.parse("""
            [profile source]
            region = us-east-1
            [profile deploy]
            role_arn = arn:aws:iam::123456789012:role/Deploy
            source_profile = source
            """, selectedProfile: "deploy")
            try await savedRules(FileManager.default.currentDirectoryPath + "/aws", key: source, chain: chain)
            return
        }
        let key = "GH_TOKEN_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let scope = try CredentialTool.gh.credentialGate(key: key)
        try check(try store.names().isEmpty, "Use an empty disposable guest")
        try store.write(JSONEncoder().encode(CredentialValue(value: "synthetic")), account: key)
        defer { try? store.delete(key) }

        // Keep a genuine signed CLI alive without executing any command.
        var pid: pid_t = 0
        var attrs: posix_spawnattr_t?
        posix_spawnattr_init(&attrs)
        defer { posix_spawnattr_destroy(&attrs) }
        posix_spawnattr_setflags(&attrs, Int16(POSIX_SPAWN_START_SUSPENDED))
        let path = "/opt/bru/pkg/gh/v2.103.3_2/gh"
        var argv = [path, "pr", "list"].map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        try check(posix_spawn(&pid, path, nil, &attrs, &argv, nil) == 0, "spawn")
        defer { if pid > 0 { kill(pid, SIGKILL); waitpid(pid, nil, 0) } }
        let target = try ProcessExecution.capture(pid)
        let gate = ToolApprovals()
        try BlessingService.shared.start(authentication: gate)
        defer { BlessingService.shared.stop() }
        defer { gate.cancelAll() }
        let verified = try await ExecutionEvidence.inspect(target, requiredTarget: target.path, kind: .github)
        let prepared = try await gate.prepareRequest(verified)
        guard let parent = prepared.evidence.configurableParents.first else { throw AuthorizationFailure("No launcher") }
        func edit(_ access: SecretGateProtection, launcher: String? = nil) throws -> Data {
            try JSONEncoder().encode(GateEdit(revision: gate.policy(for: scope).revision, launcher: launcher,
                rule: LauncherRule(access: access, runtime: .hardened)))
        }
        try await gate.editGate(edit(.noAccess), for: scope)
        var replies = [Result<String?, Error>]()
        var grants = [ActiveGrant]()
        gate.grantsChanged = { grants = $0 }
        func submit(_ connection: RequestCancellation) throws {
            replies.removeAll()
            try gate.submit(operation: .use, key: key, prepared: prepared, proposed: nil,
                cancellation: connection, notify: {}, finish: { result, _ in replies.append(result) })
        }
        func pending(_ connection: RequestCancellation = RequestCancellation()) throws -> UUID {
            try submit(connection)
            guard let id = gate.pendingSummaries.first?.id, replies.isEmpty else { throw AuthorizationFailure("Expected prompt") }
            return id
        }
        func refused(_ id: UUID, _ action: String, _ data: Data? = nil) async throws {
            do { try await gate.decide(id: id, action: action, configuration: data) }
            catch {
                try check(replies.count == 1 && gate.pendingSummaries.isEmpty && grants.isEmpty, "Reply count or grant")
                guard case .failure(let reason) = replies[0] else { throw AuthorizationFailure("Released token") }
                print(action, "refused", reason.localizedDescription)
                return
            }
            throw AuthorizationFailure("Expected refusal")
        }

        let control = try pending()
        print("timed available", gate.pendingSummaries[0].remembersApproval)
        let siblingConnection = RequestCancellation()
        try submit(siblingConnection)
        try check(gate.pendingSummaries.map(\.id) == [control] && replies.isEmpty,
                  "Concurrent matching reads should share one pending approval")
        try await gate.decide(id: control, action: "allowOnce", configuration: nil)
        for _ in 0..<100 where replies.count < 2 { try await Task.sleep(for: .milliseconds(30)) }
        try check(try replies.map { try $0.get() } == ["synthetic", "synthetic"] && gate.pendingSummaries.isEmpty,
                  "Concurrent read did not reuse the decision")
        try submit(RequestCancellation())
        try check(try replies.count == 1 && replies[0].get() == "synthetic", "No positive control")
        try submit(RequestCancellation())
        try check(try replies.count == 1 && replies[0].get() == "synthetic", "Expected process approval")
        gate.closeApprovalWindows()
        gate.setApprovalPreferences(KeychainDefaults(rememberApprovals: false))
        try await gate.decide(id: pending(), action: "allowOnce", configuration: nil)
        let fresh = RequestCancellation()
        _ = try pending(fresh)
        gate.disconnected(fresh)
        gate.setApprovalPreferences(KeychainDefaults())
        print("allow once, concurrent reads and disabling reuse passed", parent.name)
        func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap { views($0) } }
        func openEditor() throws -> NSWindow {
            guard let card = NSApp.windows.compactMap({ $0 as? ApprovalCard }).first(where: { $0.isVisible }),
                  let root = card.contentView else { throw AuthorizationFailure("Missing approval card") }
            for menu in views(root).compactMap({ $0 as? NSPopUpButton }) {
                guard let item = menu.itemArray.first(where: { $0.representedObject as? String == "configure" }) else { continue }
                menu.select(item)
                menu.sendAction(menu.action, to: menu.target)
                if let sheet = card.attachedSheet { return sheet }
            }
            throw AuthorizationFailure("No gate editor")
        }
        func click(_ title: String, in sheet: NSWindow) throws {
            guard let root = sheet.contentView, let button = views(root).compactMap({ $0 as? NSButton })
                .first(where: { $0.title == title && $0.isEnabled }) else { throw AuthorizationFailure("Missing " + title) }
            button.performClick(nil)
        }
        let original = gate.policy(for: scope)
        let cancel = try pending()
        try click("Cancel", in: openEditor())
        try await Task.sleep(for: .milliseconds(400))
        try check(gate.pendingSummaries.first?.id == cancel && replies.isEmpty && grants.isEmpty &&
                  gate.policy(for: scope) == original, "Cancel changed authority")
        let deniedSibling = RequestCancellation()
        var deniedReplies = 0
        try gate.submit(operation: .use, key: key, prepared: prepared, proposed: nil,
                        cancellation: deniedSibling, notify: {}, finish: { outcome, _ in
                            if case .failure = outcome { deniedReplies += 1 }
                        })
        try await refused(cancel, "deny")
        try check(deniedReplies == 1, "Concurrent denial failed")
        gate.closeApprovalWindows()
        print("editor cancel passed")

        let connection = RequestCancellation()
        let stale = try pending(connection)
        let sheet = try openEditor()
        gate.disconnected(connection)
        try click("Save Settings and Approve", in: sheet)
        try await Task.sleep(for: .milliseconds(400))
        try await refused(stale, "configureAndAllow", edit(.readOnly, launcher: parent.requirement))
        try check(gate.policy(for: scope) == original, "Saved stale policy")

        let interrupted = RequestCancellation()
        let claimed = try pending(interrupted)
        gate.machineAuthentication = { _, _ in gate.disconnected(interrupted) }
        try await refused(claimed, "allowOnce")
        gate.machineAuthentication = nil

        let old = try pending()
        let proposed = try edit(.readOnly, launcher: parent.requirement)
        try await gate.editGate(edit(.noAccess), for: scope)
        let newPolicy = gate.policy(for: scope)
        try check(newPolicy.revision != original.revision, "Missing policy update")
        try await refused(old, "configureAndAllow", proposed)
        try check(gate.policy(for: scope) == newPolicy, "Overwrote newer edit")

        let during = try pending()
        gate.machineAuthentication = { _, _ in
            gate.machineAuthentication = nil
            try await gate.editGate(edit(.noAccess), for: scope)
        }
        try await refused(during, "allowOnce")
        try check(gate.policy(for: scope).revision != newPolicy.revision, "Edit did not land")

        let timed = try pending()
        try submit(RequestCancellation())
        try await gate.decide(id: timed, action: "allowTimed", configuration: nil)
        for _ in 0..<100 where replies.count < 2 { try await Task.sleep(for: .milliseconds(30)) }
        try check(try grants.count == 1 && replies.map { try $0.get() } == ["synthetic", "synthetic"],
                  "Timed approval did not release both waiting requests")
        try submit(RequestCancellation())
        try check(try replies.count == 1 && replies[0].get() == "synthetic", "Grant not reused")
        try gate.controlTemporary(timed, action: "end")
        try check(grants.isEmpty, "Grant survived End")
        let reopened = try pending()
        try await gate.decide(id: reopened, action: "allowTimed", configuration: nil)
        try check(grants.count == 1, "Second grant missing")
        try await gate.editGate(edit(.noAccess), for: scope)
        try check(grants.isEmpty, "Grant survived policy edit")
        print("timed reuse, End, policy invalidation passed")

        let configured = try pending()
        try await gate.decide(id: configured, action: "configureAndAllow",
                              configuration: edit(.readOnly, launcher: parent.requirement))
        try check(try replies.count == 1 && replies[0].get() == "synthetic", "Configuration approval failed")
        let reopenedGate = ToolApprovals()
        defer { reopenedGate.cancelAll() }
        try check(reopenedGate.policy(for: scope).launchers[parent.requirement]?.access == .readOnly, "Policy not saved")
        try submit(RequestCancellation())
        try check(try replies.count == 1 && replies[0].get() == "synthetic", "Saved rule unused")
        try await gate.editGate(edit(.noAccess, launcher: parent.requirement), for: scope)
        let revoked = ToolApprovals()
        defer { revoked.cancelAll() }
        try check(revoked.policy(for: scope).launchers[parent.requirement]?.access == .noAccess, "Revocation not saved")
        print("persistent rule application and revocation passed")

        let exited = try pending()
        kill(pid, SIGKILL)
        waitpid(pid, nil, 0)
        pid = 0
        for _ in 0..<40 where replies.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        try check(replies.count == 1, "Exit did not cancel")
        try await refused(exited, "allowOnce")
        print("Direct helper checks passed")
        try await savedRules(path, key: key, launcher: parent.requirement)
        let github = GitHubService(approvals: gate)
        try github.start()
        defer { github.stop() }
        let host = "GH_TOKEN_GITHUB_COM"
        let account = try CredentialTool.gh.credentialGate(key: host)
        try store.write(JSONEncoder().encode(CredentialValue(value: "synthetic")), account: host)
        defer { try? store.delete(host) }
        let tokenArgs = ["auth", "token", "--hostname", "github.com"]
        func startCLI(_ args: [String] = tokenArgs) throws -> (Process, Pipe) {
            let client = Process(), output = Pipe()
            client.executableURL = URL(fileURLWithPath: path)
            client.arguments = args
            client.environment = ["HOME": NSHomeDirectory(), "GH_NO_UPDATE_NOTIFIER": "1", "GH_PROMPT_DISABLED": "1"]
            client.standardOutput = output
            try client.run()
            return (client, output)
        }
        func launch(_ args: [String] = tokenArgs) async throws -> (Process, Pipe, UUID) {
            let (client, output) = try startCLI(args)
            for _ in 0..<100 {
                if let id = gate.pendingSummaries.first?.id { return (client, output, id) }
                if !client.isRunning { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            if client.isRunning { client.terminate() }
            throw AuthorizationFailure("No XPC approval")
        }
        func finish(_ client: Process, _ output: Pipe, allowed: Bool) async throws {
            for _ in 0..<100 where client.isRunning { try await Task.sleep(for: .milliseconds(50)) }
            guard !client.isRunning else { client.terminate(); throw AuthorizationFailure("CLI did not exit") }
            let bytes = output.fileHandleForReading.readDataToEndOfFile()
            try check(allowed ? (client.terminationStatus == 0 && bytes == Data("synthetic\n".utf8))
                       : (client.terminationStatus != 0 && bytes.isEmpty), "Unexpected CLI output or exit")
        }
        let (good, out, goodID) = try await launch()
        try await gate.decide(id: goodID, action: "allowOnce", configuration: nil)
        try await finish(good, out, allowed: true)
        print("XPC control passed")
        let (timedCLI, timedOutput, timedID) = try await launch()
        try await gate.decide(id: timedID, action: "allowTimed", configuration: nil)
        try await finish(timedCLI, timedOutput, allowed: true)
        try check(grants.count == 1, "Disclosure grant missing")
        let (repeatCLI, repeatOutput) = try startCLI()
        try await finish(repeatCLI, repeatOutput, allowed: true)
        let (different, differentOutput, differentID) = try await launch(["auth", "token", "-h", "github.com"])
        do { try await gate.decide(id: differentID, action: "deny", configuration: nil) }
        catch let e as AuthorizationFailure where e.message.contains("You denied") {}
        try await finish(different, differentOutput, allowed: false)
        try gate.controlTemporary(timedID, action: "end")
        print("XPC disclosure reuse and argv separation passed")
        let (dead, empty, deadID) = try await launch()
        let editor = try openEditor()
        dead.terminate()
        try await finish(dead, empty, allowed: false)
        for _ in 0..<40 where !gate.pendingSummaries.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        try check(gate.pendingSummaries.isEmpty, "Disconnected CLI still pending")
        let before = gate.policy(for: account)
        try click("Save Settings and Approve", in: editor)
        try await Task.sleep(for: .milliseconds(400))
        try check(gate.policy(for: account) == before && grants.isEmpty, "Stale sheet retained authority")
        do {
            try await gate.decide(id: deadID, action: "allowOnce", configuration: nil)
            throw AuthorizationFailure("Stale request accepted")
        } catch let e as AuthorizationFailure where e.message == "Request is no longer pending." {}
        print("XPC disconnect passed")
        let (revokedCLI, noOutput, revokeID) = try await launch()
        let change = GateEdit(revision: before.revision, launcher: nil, rule: LauncherRule(access: .noAccess, runtime: .hardened))
        try await gate.editGate(JSONEncoder().encode(change), for: account)
        do {
            try await gate.decide(id: revokeID, action: "allowOnce", configuration: nil)
            throw AuthorizationFailure("Old approval survived revocation")
        } catch let e as AuthorizationFailure where e.message == "Authorization context changed." {}
        try await finish(revokedCLI, noOutput, allowed: false)
        print("XPC policy revocation passed")

        let (rotated, rotatedOutput, rotatedID) = try await launch()
        try store.write(JSONEncoder().encode(CredentialValue(value: "replacement")), account: host)
        do {
            try await gate.decide(id: rotatedID, action: "allowOnce", configuration: nil)
            throw AuthorizationFailure("Old approval survived credential rotation")
        } catch let e as AuthorizationFailure where e.message == "The credential or gate changed during approval." {}
        try await finish(rotated, rotatedOutput, allowed: false)
        try check(grants.isEmpty && gate.pendingSummaries.isEmpty, "Unexpected residual authority")
        print("XPC credential rotation passed")

        // Only the helper sees the synthetic host labels. gh continues to
        // request the host default, so changing the mapping exercises the gate.
        let config = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: config); unsetenv("GH_CONFIG_DIR") }
        try "github.com:\n  users:\n    fixture:\n    other:\n".write(to: config.appendingPathComponent("hosts.yml"),
                                                                      atomically: true, encoding: .utf8)
        setenv("GH_CONFIG_DIR", config.path, 1)
        let named = host + "_FIXTURE", other = host + "_OTHER"
        func put(_ value: String, _ key: String) throws {
            try store.write(JSONEncoder().encode(CredentialValue(value: value)), account: key)
        }
        try put("synthetic", named)
        try put("synthetic", host)
        try put("second", other)
        defer { try? store.delete(named); try? store.delete(other) }
        let namedGate = try CredentialTool.gh.credentialGate(key: named)
        let permission = GateEdit(revision: gate.policy(for: namedGate).revision, launcher: nil,
                                  rule: LauncherRule(access: .fullIncludingSecretDumps, runtime: .hardened))
        try await gate.editGate(JSONEncoder().encode(permission), for: namedGate)
        let (matched, matchedOutput) = try startCLI()
        try await finish(matched, matchedOutput, allowed: true)
        for value in ["second", "synthetic"] {
            try put(value, host)
            if value == "synthetic" { try put(value, other) }
            let (separate, noToken, separateID) = try await launch()
            do { try await gate.decide(id: separateID, action: "deny", configuration: nil) }
            catch let e as AuthorizationFailure where e.message.contains("You denied") {}
            try await finish(separate, noToken, allowed: false)
        }
        print("XPC unique, switched and ambiguous host default passed")
    }

    // Capture real argument vectors and launcher evidence without executing
    // remote operations. Read each rule back through a fresh helper gate.
    static func roleWindow(_ gate: ToolApprovals, prepared: ToolApprovals.PreparedRequest,
                           key: String, chain: AWSProfileChain) async throws {
        let scope = CredentialTool.aws.gateID(profile: chain.selected.name)
        func reset() async throws {
            let edit = GateEdit(revision: gate.policy(for: scope).revision, launcher: nil,
                                rule: LauncherRule(access: .noAccess, runtime: .hardened))
            try await gate.editGate(JSONEncoder().encode(edit), for: scope)
        }
        var replies = [Result<String?, Error>]()
        func submit(_ candidate: AWSProfileChain) throws -> RequestCancellation {
            let connection = RequestCancellation()
            replies.removeAll()
            try gate.submit(operation: .use, key: key, prepared: prepared, proposed: nil,
                            cancellation: connection, awsChain: candidate, notify: {},
                            finish: { result, _ in replies.append(result) })
            return connection
        }
        func expectPrompt(_ candidate: AWSProfileChain) throws {
            let connection = try submit(candidate)
            try check(replies.isEmpty && gate.pendingSummaries.count == 1, "Unexpected AWS grant reuse")
            gate.disconnected(connection)
        }
        try await reset()
        _ = try submit(chain)
        guard let request = gate.pendingSummaries.first else { throw AuthorizationFailure("Missing AWS prompt") }
        try await gate.decide(id: request.id, action: "allowTimed", configuration: nil)
        try check(try replies.count == 1 && replies[0].get() == "synthetic", "AWS approval failed")
        _ = try submit(chain)
        try check(try replies.count == 1 && replies[0].get() == "synthetic", "Matching role not reusable")
        for (profile, region, role) in [("staging", "us-east-1", "Deploy"),
                                       ("deploy", "us-west-2", "Deploy"),
                                       ("deploy", "us-east-1", "Other")] {
            let changed = try AWSProfileChain.parse("""
            [profile source]
            region = \(region)
            [profile \(profile)]
            role_arn = arn:aws:iam::123456789012:role/\(role)
            source_profile = source
            """, selectedProfile: profile)
            try expectPrompt(changed)
        }
        _ = try submit(chain)
        try check(try replies.count == 1 && replies[0].get() == "synthetic", "Original grant disappeared")
        try await reset()
        try expectPrompt(chain)
        print("AWS profile, role, region and policy revision isolation passed")
    }

    static func googleContext(_ account: String = "a@example.invalid", project: String = "alpha",
                              billing: String = "bill") throws -> GcloudContext {
        let fields = ["account": account, "universe": "googleapis.com", "project": project, "billing_project": billing]
        return try JSONDecoder().decode(GcloudContext.self, from: JSONEncoder().encode(fields))
    }

    static func googleWindow(_ gate: ToolApprovals, prepared: ToolApprovals.PreparedRequest,
                             context: GcloudContext) async throws {
        let scope = CredentialTool.gcloud.gateID(profile: context.account)
        let edit = GateEdit(revision: gate.policy(for: scope).revision, launcher: nil,
                            rule: LauncherRule(access: .noAccess, runtime: .hardened))
        try await gate.editGate(JSONEncoder().encode(edit), for: scope)
        var active = [ActiveGrant]()
        gate.grantsChanged = { active = $0 }
        var replies = [Result<String?, Error>]()
        func submit(_ candidate: GcloudContext) throws -> RequestCancellation {
            let connection = RequestCancellation()
            replies.removeAll()
            try gate.submit(operation: .use, key: GcloudContext.key(for: candidate.account), prepared: prepared,
                            proposed: nil, cancellation: connection, gcloudContext: candidate,
                            performOAuth: { "synthetic" }, notify: {}, finish: { result, _ in replies.append(result) })
            return connection
        }
        func prompt(_ candidate: GcloudContext) throws {
            let connection = try submit(candidate)
            try check(replies.isEmpty && gate.pendingSummaries.count == 1, "Unexpected gcloud grant reuse")
            gate.disconnected(connection)
        }
        _ = try submit(context)
        guard let request = gate.pendingSummaries.first else { throw AuthorizationFailure("Missing gcloud prompt") }
        try await gate.decide(id: request.id, action: "allowTimed", configuration: nil)
        try check(try replies.count == 1 && replies[0].get() == "synthetic", "gcloud approval failed")
        _ = try submit(context)
        try check(try replies.count == 1 && replies[0].get() == "synthetic", "Matching grant not reusable")
        try prompt(googleContext(project: "beta"))
        try prompt(googleContext(billing: "other"))
        try prompt(googleContext("b@example.invalid"))
        guard let grant = active.first else { throw AuthorizationFailure("Missing gcloud grant") }
        try gate.controlTemporary(grant.id, action: "end")
        try prompt(context)
        let saved = GateEdit(revision: gate.policy(for: scope).revision, launcher: nil,
                             rule: LauncherRule(access: .fullExceptSecretDumps, runtime: .hardened))
        try await gate.editGate(JSONEncoder().encode(saved), for: scope)
        for destination in [try googleContext(project: "beta"), try googleContext(billing: "other")] {
            _ = try submit(destination)
            try check(try replies.count == 1 && replies[0].get() == "synthetic", "Saved account rule lost")
        }
        try prompt(googleContext("b@example.invalid"))
        for operation in [CredentialOperation.save, .delete] {
            gate.closeApprovalWindows()
            let connection = RequestCancellation()
            var performed = false
            try gate.submit(operation: operation, key: GcloudContext.key(for: context.account), prepared: prepared,
                            proposed: operation == .save ? "fixture" : nil, cancellation: connection,
                            gcloudContext: context, performOAuth: { performed = true; return nil },
                            notify: {}, finish: { _, _ in })
            guard let pending = gate.pendingSummaries.first else { throw AuthorizationFailure("Missing mutation prompt") }
            do { try await gate.decide(id: pending.id, action: "deny", configuration: nil) }
            catch let error as AuthorizationFailure where error.message.contains("You denied") {}
            try check(!performed && gate.pendingSummaries.isEmpty, "Denied mutation performed")
        }
        print("gcloud timed grant, revocation, saved account scope and mutation denials passed")
    }

    static func doctlWindow(_ gate: ToolApprovals, prepared: ToolApprovals.PreparedRequest,
                            context: CloudSessionContext) async throws {
        let scope = CredentialTool.doctl.gateID(profile: context.profile)
        let other = CloudSessionContext(profile: "personal")
        func setAccess(_ access: SecretGateProtection) async throws {
            let edit = GateEdit(revision: gate.policy(for: scope).revision, launcher: nil,
                                rule: LauncherRule(access: access, runtime: .hardened))
            try await gate.editGate(JSONEncoder().encode(edit), for: scope)
        }
        var active = [ActiveGrant]()
        gate.grantsChanged = { active = $0 }
        var replies = [Result<String?, Error>]()
        var performed = 0
        func submit(_ candidate: CloudSessionContext, operation: CredentialOperation = .use, client: ToolApprovals.PreparedRequest? = nil) throws {
            replies.removeAll()
            try gate.submit(operation: operation, key: candidate.key(for: .doctl), prepared: client ?? prepared,
                            proposed: operation == .save ? "{}" : nil, cancellation: RequestCancellation(),
                            cloudContext: candidate, performOAuth: { performed += 1; return candidate.profile },
                            notify: {}, finish: { result, _ in replies.append(result) })
        }
        func deny(_ candidate: CloudSessionContext, operation: CredentialOperation = .use) async throws {
            let before = performed
            // Each denied command must have a distinct execution.
            let evidence = prepared.evidence
            let path = evidence.target.path
            let pid = try suspendedClient(path, arguments: evidence.arguments)
            defer { kill(pid, SIGKILL); waitpid(pid, nil, 0) }
            let verified = try await ExecutionEvidence.inspect(ProcessExecution.capture(pid), requiredTarget: path, kind: .doctl)
            let client = try await gate.prepareRequest(verified)
            try submit(candidate, operation: operation, client: client)
            guard let request = gate.pendingSummaries.first, replies.isEmpty else {
                throw AuthorizationFailure("Missing doctl review for " + candidate.profile + " " + operation.rawValue)
            }
            do { try await gate.decide(id: request.id, action: "deny", configuration: nil) }
            catch let error as AuthorizationFailure where error.message.contains("You denied") {}
            try check(before == performed && gate.pendingSummaries.isEmpty, "Denied doctl operation performed")
        }
        func allowed() throws {
            try check(try replies.count == 1 && replies[0].get() == context.profile, "Expected work context only")
        }
        try await setAccess(.noAccess)
        try submit(context)
        guard let request = gate.pendingSummaries.first else { throw AuthorizationFailure("Missing doctl prompt") }
        try await gate.decide(id: request.id, action: "allowTimed", configuration: nil)
        try allowed()
        try submit(context)
        try allowed()
        try await deny(other)
        guard let grant = active.first else { throw AuthorizationFailure("Missing doctl grant") }
        try gate.controlTemporary(grant.id, action: "end")
        try await deny(context)
        try await setAccess(.fullIncludingSecretDumps)
        try submit(context)
        try allowed()
        try await deny(other)
        try await deny(context, operation: .save)
        try await deny(context, operation: .delete)
        try await setAccess(.readOnly)
        try await deny(context)
        print("doctl grant reuse, context isolation, revocation and mutation denials passed")
    }

    static func suspendedClient(_ path: String, arguments: [String]) throws -> pid_t {
        var pid: pid_t = 0
        var attrs: posix_spawnattr_t?
        try check(posix_spawnattr_init(&attrs) == 0, "spawn attributes")
        defer { posix_spawnattr_destroy(&attrs) }
        try check(posix_spawnattr_setflags(&attrs, Int16(POSIX_SPAWN_START_SUSPENDED)) == 0, "suspend")
        var argv = ([path] + arguments).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        try check(posix_spawn(&pid, path, nil, &attrs, &argv, nil) == 0, "spawn")
        return pid
    }

    static func savedRules(_ path: String, key: String, launcher: String? = nil, chain: AWSProfileChain? = nil, google: GcloudContext? = nil,
                           doctl: CloudSessionContext? = nil, session: CredentialTool? = nil) async throws {
        let tool: CredentialTool
        let kind: ManagedTarget
        let commands: [[String]]
        let flyPaths = ["flyctl status", "flyctl deploy", "flyctl auth token", "flyctl logs"]
        if session == .az {
            tool = .az
            kind = .az
            commands = [["group", "list"], ["account", "set", "--subscription", "fixture"], ["account", "get-access-token"], ["future"]]
        } else if session == .firebase {
            tool = .firebase
            kind = .firebase
            commands = [["projects:list"], ["deploy"], ["functions:secrets:access", "key"], ["future"]]
        } else if session == .vercel {
            tool = .vercel
            kind = .vercel
            commands = [["list"], ["deploy"], ["env", "pull"], ["future"]]
        } else if session == .cf {
            tool = .cf
            kind = .cf
            commands = [["zones", "list"], ["zones", "delete"], ["accounts", "tokens", "create"], ["future"]]
        } else if session == .keyring {
            tool = .keyring
            kind = .keyring
            commands = [["get", "fixture", "account"], ["set", "fixture", "account"], ["del", "fixture", "account"]]
        } else if session == .supabase {
            tool = .supabase
            kind = .supabase
            commands = [["projects", "list"], ["functions", "deploy", "hello"], ["projects", "api-keys"], ["future"]]
        } else if session == .railway {
            tool = .railway
            kind = .railway
            commands = [["status"], ["service", "restart"], ["variables", "list"], ["future"]]
        } else if session == .fly {
            tool = .fly
            kind = .fly
            commands = [["status", "-a", "alpha"], ["deploy", "-a", "alpha"], ["auth", "token"], ["logs", "-a", "alpha"]]
        } else if doctl != nil {
            tool = .doctl
            kind = .doctl
            commands = [["compute", "droplet", "list"], ["compute", "droplet", "delete", "123"],
                        ["auth", "token"], ["compute", "droplet", "ssh", "123"]]
        } else if google != nil {
            tool = .gcloud
            kind = .gcloud
            commands = [["projects", "list"], ["services", "enable", "fixture"],
                        ["secrets", "versions", "access", "latest", "--secret", "fixture"],
                        ["run", "services", "describe", "fixture"]]
        } else if chain != nil {
            tool = .aws
            kind = .aws
            commands = [["s3", "ls"], ["ec2", "start-instances"], ["iam", "list-users"], ["s3", "fixture-unknown"]]
        } else {
            tool = .gh
            kind = .github
            commands = [["pr", "list"], ["pr", "checkout", "123"], ["pr", "merge", "123"], ["auth", "token"], ["fixture-unknown"]]
        }
        let cloud = tool.usesCloudSession ? CloudSessionContext.profile(forKey: key).map { CloudSessionContext(profile: $0) } : nil
        let scope = try tool.hasCredentialGates ? tool.credentialGate(key: key, awsChain: chain) : tool.rawValue
        guard let policyTool = GatePolicyTool(rawValue: tool.rawValue) else { throw AuthorizationFailure("Missing UI policy") }
        let track = GatePolicyRegions(tool: policyTool, protection: .noAccess, denial: nil)
        var cases = 0
        for (index, command) in commands.enumerated() {
            // Keyring mutations require an explicit prompt regardless of the use policy.
            let column = tool == .keyring ? min(index, 1) : index
            let operation: CredentialOperation = tool == .keyring ? [.use, .save, .delete][index] : .use
            // Vary the resolved AWS chain with identical write arguments.
            let prefix = column == 1 ? [] : chain.map { ["--profile", $0.selected.name] } ?? []
            let pid = try suspendedClient(path, arguments: prefix + command)
            defer { kill(pid, SIGKILL); waitpid(pid, nil, 0) }
            let target = try ProcessExecution.capture(pid)
            let verified = try await ExecutionEvidence.inspect(target, requiredTarget: path, kind: kind)
            let writer = ToolApprovals(tool: tool)
            defer { writer.cancelAll() }
            let prepared = try await writer.prepareRequest(verified)
            for allow in 0...track.levels.count {
                for deny in allow...track.columnCount {
                    let rule = LauncherRule(access: track.protection(at: allow), denial: track.denial(at: deny), runtime: .hardened)
                    let edit = GateEdit(revision: writer.policy(for: scope).revision, launcher: launcher, rule: rule)
                    try await writer.editGate(JSONEncoder().encode(edit), for: scope)
                    let reader = ToolApprovals(tool: tool)
                    defer { reader.cancelAll() }
                    let saved = reader.policy(for: scope)
                    let loaded = launcher.map { saved.launchers[$0] } ?? saved.defaultRule
                    try check(loaded == rule, "Rule did not persist")
                    if let chain {
                        let sourceGate = tool.gateID(profile: chain.profiles[0].name)
                        try check(reader.policy(for: sourceGate).defaultAccess == .readOnly, "Role changed source permissions")
                    }
                    let connection = RequestCancellation()
                    var replies = [Result<String?, Error>]()
                    func submit(_ prepared: ToolApprovals.PreparedRequest, _ connection: RequestCancellation,
                                record: Data? = nil) throws {
                        replies.removeAll()
                        try reader.submit(operation: operation, key: key, prepared: prepared, proposed: operation == .save ? "fixture" : nil,
                            cancellation: connection, awsChain: chain, gcloudContext: google,
                            cfContext: tool == .cf ? CloudflareContext(profile: "Work", account: "", zone: "", operation: command.joined(separator: " ")) : nil,
                            flyContext: session == .fly ? FlyContext(app: nil, command: flyPaths[column]) : nil,
                            cloudContext: cloud, sessionRecord: record,
                            performOAuth: google == nil && doctl == nil && session == nil ? nil : { "synthetic" }, notify: {}, finish: { result, _ in replies.append(result) })
                    }
                    do {
                        try submit(prepared, connection)
                    } catch let error as AuthorizationFailure where operation == .use && column >= deny && error.message.contains(" denies ") {
                        try check(replies.isEmpty && reader.pendingSummaries.isEmpty, "Denied request escaped")
                        cases += 1
                        continue
                    }
                    if operation == .use && column < allow {
                        try check(try replies.count == 1 && replies[0].get() == "synthetic", "Expected saved approval")
                    } else {
                        try check((operation != .use || column < deny) && replies.isEmpty && reader.pendingSummaries.count == 1,
                                  "Expected prompt for \(command) at \(allow)/\(deny)")
                        if allow == 0 && deny == track.columnCount &&
                            (index == 0 || (tool == .aws && index == 2)) {
                            let first = reader.pendingSummaries[0].id
                            try await reader.decide(id: first, action: "allowOnce", configuration: nil)
                            try check(try replies.count == 1 && replies[0].get() == "synthetic", "First use failed")
                            let next = try await reader.prepareRequest(ExecutionEvidence.inspect(target, requiredTarget: path, kind: kind))
                            try submit(next, RequestCancellation())
                            if index == 0 {
                                try check(try replies.count == 1 && replies[0].get() == "synthetic" &&
                                          reader.pendingSummaries.isEmpty, "Repeat read prompted")
                                let second = try suspendedClient(path, arguments: prefix + command)
                                defer { kill(second, SIGKILL); waitpid(second, nil, 0) }
                                let other = try await reader.prepareRequest(ExecutionEvidence.inspect(ProcessExecution.capture(second), requiredTarget: path, kind: kind))
                                let otherConnection = RequestCancellation()
                                try submit(other, otherConnection)
                                try check(replies.isEmpty && reader.pendingSummaries.count == 1, "Approval crossed processes")
                                reader.disconnected(otherConnection)
                                if tool.oauthService != nil && tool != .keyring {
                                    try submit(next, RequestCancellation(), record: Data("different".utf8))
                                } else {
                                    reader.closeApprovalWindows()
                                    try submit(next, RequestCancellation())
                                }
                            }
                            try check(replies.isEmpty && reader.pendingSummaries.count == 1, "Fresh review expected")
                            let id = reader.pendingSummaries[0].id
                            do { try await reader.decide(id: id, action: "deny", configuration: nil) }
                            catch let error as AuthorizationFailure where error.message.contains("You denied") {}
                            do {
                                try submit(next, RequestCancellation())
                                throw AuthorizationFailure("Denial did not follow process")
                            } catch let error as AuthorizationFailure where error.message.contains("You denied this command") {}
                            try check(replies.isEmpty && reader.pendingSummaries.isEmpty, "Denial escaped")
                            print(tool.rawValue, "process decisions passed", command)
                        } else {
                            reader.disconnected(connection)
                        }
                    }
                    cases += 1
                }
            }
            if let doctl, column == 1 {
                try await doctlWindow(writer, prepared: prepared, context: doctl)
            }
            if let google, column == 1 {
                try await googleWindow(writer, prepared: prepared, context: google)
            }
            if let chain, column == 1 {
                try await roleWindow(writer, prepared: prepared, key: key, chain: chain)
            }
        }
        try check(cases == (tool == .gh ? 100 : tool == .keyring ? 15 : 56), "Incomplete rule matrix")
        print(tool.rawValue, "persisted permissions passed", cases)
    }

    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw AuthorizationFailure(message) }
    }
}
