import CProcessInfo
import Foundation
import Testing
@testable import IrnBruAuthorization

@Test func intermediaryApprovalWindowMatchesTheRouteWithoutInheritingStandingPermissions() throws {
    var raw = AVProcessIdentity()
    try #require(av_process_identity(getpid(), &raw))
    let app = ProcessExecution(raw)
    let launcher = VerifiedLauncher(execution: app, identifier: "app", requirement: "app", runtime: .hardened, name: "App")
    let target = try ProcessExecution.capture(getppid())
    func evidence(version: Int32, includesIntermediary: Bool, path: String = "/fixture/Python") -> ExecutionEvidence {
        var identity = raw
        identity.pid = target.pid + 1
        identity.pidversion = version
        withUnsafeMutableBytes(of: &identity.path) { bytes in
            bytes.initializeMemory(as: UInt8.self, repeating: 0)
            bytes.copyBytes(from: path.utf8)
        }
        let ancestors = includesIntermediary ? [ProcessExecution(identity), app] : [app]
        var evidence = ExecutionEvidence(kind: .gpg, target: target, targetCodeHash: Data(), ancestors: ancestors,
                                         launchers: includesIntermediary ? [] : [launcher], arguments: ["--detach-sign"], workingDirectory: "/")
        if includesIntermediary {
            evidence.launcherBehindIntermediary = launcher
            evidence.launcherInheritanceBlocked = "Python needs approval."
        }
        return evidence
    }
    let blocked = evidence(version: 1, includesIntermediary: true)
    #expect(blocked.admitsApprovalWindow(launcher, legacyRule: nil))
    #expect(!blocked.admitsLauncher(launcher))
    #expect(blocked.configurableParents.isEmpty)
    let git = evidence(version: 1, includesIntermediary: true, path: "/usr/bin/git")
    #expect(!git.admitsApprovalWindow(launcher, legacyRule: nil))
    #expect(evidence(version: 1, includesIntermediary: false).admitsApprovalWindow(launcher, legacyRule: nil))
    let policy = UUID()
    func scope(_ evidence: ExecutionEvidence) throws -> ApprovalWindowScope {
        let request = try CredentialRequest(operation: .use, key: GPGConfiguration.account(1), credentialRevision: nil,
                                            evidence: evidence, tool: .gpg, sshContext: "Signing fixture")
        var scope = ApprovalWindowScope(launcher: launcher, gate: "gpg", policyRevision: policy, machineRevision: nil,
            launcherSettingsRevision: nil, task: nil, classification: request.classification,
            credential: request.key, credentialRevision: nil, awsChain: nil, destinations: [])
        try scope.bindOperation(request)
        return scope
    }
    var windows = ApprovalWindows(duration: .two)
    windows.open(try scope(blocked), title: "App")
    #expect(try windows.allows(scope(blocked)))
    #expect(try !windows.allows(scope(evidence(version: 2, includesIntermediary: true))))
    #expect(try !windows.allows(scope(evidence(version: 2, includesIntermediary: true, path: "/other/Python"))))
    #expect(try !windows.allows(scope(evidence(version: 2, includesIntermediary: false))))

    // A live launcher alone cannot keep a stale process chain in the menu.
    var live = try scope(blocked)
    live.intermediaryRoute = [.process(target)]
    let id = UUID()
    windows.open(live, title: "Live", id: id)
    #expect(windows.activeGrants().map(\.id) == [id])
    #expect(try !windows.allows(scope(blocked)))
}

@Test func gpgWindowSurvivesVerifiedGitInvocationsUnderTheSameHelper() throws {
    let helper = try ProcessExecution.capture(getpid())
    let app = try ProcessExecution.capture(getppid())
    let launcher = VerifiedLauncher(execution: app, identifier: "app", requirement: "app", runtime: .hardened, name: "ChatGPT")
    let policy = UUID()
    let task = AgentTaskContext(provider: .codex, id: UUID())

    func scope(git: ProcessExecution, target: ProcessExecution, intermediary: ProcessExecution) throws -> ApprovalWindowScope {
        var evidence = ExecutionEvidence(kind: .gpg, target: target, targetCodeHash: Data(),
            ancestors: [git, intermediary, app], launchers: [],
            arguments: ["--status-fd=2", "-bsau", "Test <test@example.com>"], workingDirectory: "/")
        _ = try ExecutionEvidence.ancestry(of: target, kind: .gpg, settings: LauncherSettings(),
            onVerifiedGit: { evidence.verifiedGitParents.insert($0) })
        try #require(evidence.verifiedGitParents == [git])
        evidence.launcherBehindIntermediary = launcher
        evidence.launcherInheritanceBlocked = "The test helper needs approval."
        #expect(!evidence.admitsLauncher(launcher))
        if intermediary == helper {
            #expect(evidence.admitsApprovalWindow(launcher, legacyRule: nil))
        }

        let request = try CredentialRequest(operation: .use, key: GPGConfiguration.account(1), credentialRevision: nil,
            evidence: evidence, tool: .gpg, sshContext: "Signing fixture")
        var scope = ApprovalWindowScope(launcher: launcher, gate: "gpg", policyRevision: policy, machineRevision: nil,
            launcherSettingsRevision: nil, task: task, classification: request.classification,
            credential: request.key, credentialRevision: nil, awsChain: nil, destinations: [])
        try scope.bindOperation(request)
        return scope
    }

    // Stand in for the signer with a child that waits for EOF. Capture and bind
    // each real Git execution while it is alive, without invoking a signing key.
    func withGit(_ body: (ProcessExecution, ProcessExecution) throws -> Void) throws {
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-c", "alias.probe=!echo $$; read line || exit 0", "probe"]
        process.environment = ["PATH": "/usr/bin:/bin", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"]
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        defer {
            try? input.fileHandleForWriting.close()
            process.waitUntilExit()
        }
        let line = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
        let pid = try #require(Int32(line.trimmingCharacters(in: .whitespacesAndNewlines)))
        let git = try ProcessExecution.capture(process.processIdentifier)
        try #require(try git.isGitSSHParent())
        try body(git, ProcessExecution.capture(pid))
    }

    var windows = ApprovalWindows()
    let id = UUID()
    try withGit { git, target in
        let first = try scope(git: git, target: target, intermediary: helper)
        var summary = ApprovalSummary(id: id, title: "Allow GPG signing?", credential: first.credential,
            launcher: launcher.name, classification: "Local Write", details: "",
            remembersApproval: true, canDenyTwoMinutes: false)
        summary.signingKeyName = "Test"
        summary.describeLauncher(launcher)
        summary.describeIntermediaries(first.intermediaryRoute)
        #expect(summary.offersWindowChoice)
        #expect(summary.primaryAllowAction == "allowOnce")
        #expect(summary.windowNotice?.contains("Verified Git processes can restart") == true)
        windows.open(first, title: "Signing", id: id)
        #expect(windows.allows(first))
    }
    var menu = windows
    #expect(menu.activeGrants().map(\.id) == [id])
    try withGit { git, target in
        let next = try scope(git: git, target: target, intermediary: helper)
        #expect(windows.matching(next) == id)
        var different = next
        different.intermediaryRoute = [.process(helper)]
        #expect(!windows.allows(different))
        different.intermediaryRoute = [.process(helper), .verifiedGit(path: git.path, uid: git.uid, session: git.session)]
        #expect(!windows.allows(different))
        different.intermediaryRoute = [.process(git), .process(helper)]
        #expect(!windows.allows(different))

        // Hold Git constant so a Git mismatch cannot mask a helper mismatch.
        var control = ApprovalWindows()
        control.open(next, title: "Signing")
        #expect(control.allows(next))
        var replacement = AVProcessIdentity()
        try #require(av_process_identity(helper.pid, &replacement))
        replacement.pidversion += 1
        let changed = try scope(git: git, target: target, intermediary: ProcessExecution(replacement))
        #expect(!control.allows(changed))
    }
}

@Test func approvalWindowMatchesOnlyTheReviewedScope() throws {
    let process = try ProcessExecution.capture(getpid())
    func launcher(_ execution: ProcessExecution) -> VerifiedLauncher {
        VerifiedLauncher(execution: execution, identifier: "test", requirement: "test", runtime: .hardened, name: "Test")
    }
    let policy = UUID()
    func scope(_ classification: SecretGateRequestClassification) -> ApprovalWindowScope {
        ApprovalWindowScope(launcher: launcher(process), gate: "gh", policyRevision: policy, machineRevision: nil,
                            launcherSettingsRevision: nil, task: nil, classification: classification,
                            credential: "work", credentialRevision: nil, awsChain: nil, destinations: [])
    }
    let reviewed = scope(.localWrite)
    let start = ContinuousClock.now
    var windows = ApprovalWindows(duration: .two)
    let openingRequest = UUID()
    let opened = windows.open(reviewed, title: "Test", id: openingRequest, now: start)
    #expect(opened)
    #expect(windows.allows(reviewed, now: start + .seconds(119)))
    var live = windows
    let grants = live.summaries(now: start + .seconds(119))
    #expect(grants.map(\.id) == [openingRequest])
    #expect(grants.first?.remaining == 1)
    live.end(openingRequest)
    #expect(live.summaries(now: start + .seconds(119)).isEmpty)
    live = windows
    #expect(live.summaries(now: start + .seconds(120)).isEmpty)
    #expect(!windows.allows(reviewed, now: start + .seconds(120)))
    func rejects(_ change: (inout ApprovalWindowScope) -> Void) -> Bool {
        var other = reviewed
        change(&other)
        return !windows.allows(other, now: start)
    }
    #expect(rejects { $0.operation = .save })
    #expect(rejects { $0.serviceGeneration = UUID() })
    #expect(rejects { $0.scriptRevisions = [UUID()] })
    #expect(rejects { $0.commandDigest = Data([1]) })
    #expect(rejects { $0.gitSSH = GitSSHOperation(service: "git-receive-pack", destination: "git@host", repository: "work") })
    #expect(rejects { $0.gate = "aws" })
    #expect(rejects { $0.classification = .mutating })
    #expect(rejects { $0.classification = .readOnly })
    #expect(rejects { $0.policyRevision = UUID() })
    #expect(rejects { $0.machineRevision = UUID() })
    #expect(rejects { $0.launcherSettingsRevision = UUID() })
    #expect(rejects { $0.credential = "personal" })
    #expect(rejects { $0.credentialRevision = UUID() })
    #expect(rejects { $0.destinations = ["staging"] })
    #expect(rejects { $0.task = AgentTaskContext(provider: .codex, id: UUID()) })
    var git = scope(.readOnly)
    git.gate = "ssh-agent/work"
    git.credential = "work-key"
    let read = GitSSHOperation(service: "git-upload-pack", destination: "git@host", repository: "work/repo")
    git.gitSSH = read
    windows.open(git, title: "Git read", now: start)
    #expect(windows.allows(git, now: start + .seconds(1)))
    for changed in [
        GitSSHOperation(service: "git-receive-pack", destination: read.destination, repository: read.repository),
        GitSSHOperation(service: "git-upload-archive", destination: read.destination, repository: read.repository),
        GitSSHOperation(service: read.service, destination: "git@other", repository: read.repository),
        GitSSHOperation(service: read.service, destination: read.destination, repository: "work/other"),
        nil
    ] {
        var other = git
        other.gitSSH = changed
        #expect(!windows.allows(other, now: start))
    }
    git.credential = "other-key"
    #expect(!windows.allows(git, now: start))
    let unknown = scope(.unknown)
    let openedUnknown = windows.open(unknown, title: "Unknown", now: start)
    #expect(!openedUnknown)
    #expect(!windows.allows(unknown, now: start))
    var save = scope(.localWrite)
    save.operation = .save
    let saveID = UUID()
    windows.open(save, title: "Save", id: saveID, now: start)
    let revision = UUID()
    windows.updateCredentialRevision(for: saveID, to: revision)
    #expect(!windows.allows(save, now: start))
    save.credentialRevision = revision
    #expect(windows.allows(save, now: start + .seconds(119)))
    #expect(!windows.allows(save, now: start + .seconds(120)))
    let config = """
    [profile source]
    region = us-east-1
    [profile production]
    source_profile = source
    role_arn = arn:aws:iam::123456789012:role/Production
    """
    let source = try AWSProfileChain.parse(config, selectedProfile: "source", storedProfiles: ["source"])
    let production = try AWSProfileChain.parse(config, selectedProfile: "production", storedProfiles: ["source"])
    var aws = reviewed
    aws.gate = "aws"
    aws.awsChain = source
    windows.open(aws, title: "Source", now: start)
    aws.awsChain = production
    #expect(!windows.allows(aws, now: start))
    var raw = AVProcessIdentity()
    try #require(av_process_identity(getpid(), &raw))
    raw.start_usec += 1
    #expect(rejects { $0.launcher = launcher(ProcessExecution(raw)) })
    raw.start_usec -= 1
    raw.pidversion += 1
    #expect(rejects { $0.launcher = launcher(ProcessExecution(raw)) })
    let summaries = windows.summaries(now: start + .seconds(119)).filter { $0.name == "Test" }
    #expect(summaries.map(\.remaining) == [1])
    windows.end(try #require(summaries.first).id)
    #expect(!windows.allows(reviewed, now: start))
}

@Test(arguments: ApprovalDuration.allCases) func successfulUsesRenewOnlyTheMatchingLiveWindow(duration: ApprovalDuration) throws {
    let launcher = VerifiedLauncher(execution: try ProcessExecution.capture(getpid()), identifier: "test",
        requirement: "test", runtime: .hardened, name: "Test")
    let scope = ApprovalWindowScope(launcher: launcher, gate: "gh", policyRevision: UUID(), machineRevision: nil,
        launcherSettingsRevision: nil, task: nil, classification: .localWrite, credential: "work",
        credentialRevision: nil, awsChain: nil, destinations: [])
    var other = scope
    other.credential = "personal"
    let start = ContinuousClock.now
    let seconds = duration.rawValue * 60
    var windows = ApprovalWindows(duration: duration)
    windows.open(scope, title: "Work", now: start)
    windows.open(other, title: "Personal", now: start)
    let id = try #require(windows.matching(scope, now: start + .seconds(seconds - 1)))
    windows.renew(id, now: start + .seconds(seconds - 1))
    #expect(!windows.allows(other, now: start + .seconds(seconds)))
    let secondUse = start + .seconds(2 * (seconds - 1))
    #expect(windows.matching(scope, now: secondUse) == id)
    windows.renew(id, now: secondUse)
    let grants = windows.summaries(now: secondUse)
    #expect(grants.map(\.id) == [id])
    #expect(grants.first?.remaining == seconds)

    var closed = windows
    closed.end(id)
    closed.renew(id, now: secondUse)
    #expect(!closed.allows(scope, now: secondUse))

    let expiry = secondUse + .seconds(seconds)
    windows.renew(id, now: expiry)
    #expect(!windows.allows(scope, now: expiry))
    windows.open(scope, title: "New approval", now: expiry)
    windows.renew(id, now: expiry + .seconds(seconds - 1))
    #expect(!windows.allows(scope, now: expiry + .seconds(seconds)))
}

@Test func approvalLabelsExpandOnlyForDistinctTasksThatCollide() throws {
    func grant(_ uuid: String) throws -> ActiveGrant {
        let task = AgentTaskContext(provider: .codex, id: try #require(UUID(uuidString: uuid)))
        return ActiveGrant(id: UUID(), title: "GitHub", task: task, remaining: 60)
    }
    let first = try grant("01A27A71-5A86-7A62-A3A8-C09176EDEFE7")
    let second = try grant("01A27A71-6E8C-7E02-9745-9C060AA1ABAB")
    let collision = try grant("01A27A71-8205-7610-B906-923E59CDEFE7")
    var active = [first, second, first, collision]
    #expect(active.summaries().map(\.name) == [
        "GitHub · Codex task 01A2…EDEFE7",
        "GitHub · Codex task 01A2…ABAB",
        "GitHub · Codex task 01A2…EDEFE7",
        "GitHub · Codex task 01A2…CDEFE7",
    ])
    active.removeLast()
    #expect(active.summaries().first?.name == "GitHub · Codex task 01A2…EFE7")
}

@Test func missingAndUnverifiableTaskLabelsAreDistinct() {
    #expect(AgentTaskIdentity(environment: [:]) == .absent)
    #expect(AgentTaskIdentity(environment: ["CODEX_THREAD_ID": "invalid"]) == .unavailable)
    let id = UUID()
    #expect(AgentTaskIdentity(environment: ["CODEX_THREAD_ID": id.uuidString]) == .identified(.init(provider: .codex, id: id)))
    #expect(AgentTaskIdentity(environment: ["CODEX_THREAD_ID": id.uuidString, "CLAUDE_CODE_SESSION_ID": id.uuidString]) == .unavailable)
}

@Test func approvalDurationSettingsRoundTripAndRejectUnsupportedIntervals() throws {
    #expect(KeychainDefaults().approvalDuration == .five)
    for duration in ApprovalDuration.allCases {
        let defaults = KeychainDefaults(approvalDuration: duration)
        let encoded = try JSONEncoder().encode(defaults)
        #expect(try JSONDecoder().decode(KeychainDefaults.self, from: encoded) == defaults)
    }
    let invalid = Data(#"{"revision":"\#(UUID())","syncEnabled":true,"accessibleAfterFirstUnlock":true,"approvalDuration":999}"#.utf8)
    #expect(throws: DecodingError.self) { try JSONDecoder().decode(KeychainDefaults.self, from: invalid) }
}

@Test func existingKeychainDefaultsEnableApprovalWindows() throws {
    let revision = UUID()
    let legacy = Data(#"{"revision":"\#(revision)","syncEnabled":false,"accessibleAfterFirstUnlock":false}"#.utf8)
    let defaults = try JSONDecoder().decode(KeychainDefaults.self, from: legacy)
    #expect(defaults.rememberApprovals)
    #expect(defaults.approvalDuration == .five)
    #expect(defaults.revision == revision)
    #expect(!defaults.syncEnabled)
}

@Test func ordinarySSHWindowCoversDifferentCommandsButKeepsTaskKeyAndGitBoundaries() throws {
    let process = try ProcessExecution.capture(getpid())
    let launcher = VerifiedLauncher(execution: process, identifier: "test", requirement: "test", runtime: .hardened, name: "Test")
    let key = sshCredentialSecretName
    let revision = UUID()
    let policy = UUID()
    func scope(_ arguments: [String], git: GitSSHOperation? = nil) throws -> ApprovalWindowScope {
        let evidence = ExecutionEvidence(kind: .sshClient, target: process, targetCodeHash: Data(), ancestors: [],
            launchers: [launcher], arguments: arguments, workingDirectory: "/")
        let request = try CredentialRequest(operation: .use, key: key, credentialRevision: revision,
            evidence: evidence, tool: .ssh, gitSSH: git, sshContext: "fixture")
        var scope = ApprovalWindowScope(launcher: launcher, gate: "ssh-agent/test", policyRevision: policy,
            machineRevision: nil, launcherSettingsRevision: nil, task: nil, classification: request.classification,
            credential: key, credentialRevision: revision, awsChain: nil, destinations: [])
        try scope.bindOperation(request)
        return scope
    }
    var windows = ApprovalWindows(duration: .two)
    windows.open(try scope(["build-host", "uname"]), title: "Test")
    var other = try scope(["-p", "2222", "deploy-host", "uptime"])
    #expect(windows.allows(other))
    other.task = AgentTaskContext(provider: .codex, id: UUID())
    #expect(!windows.allows(other))
    other.task = nil
    other.credential = "another-key"
    #expect(!windows.allows(other))
    let git = GitSSHOperation(service: "git-receive-pack", destination: "git@deploy-host", repository: "work")
    #expect(try !windows.allows(scope(["deploy-host"], git: git)))
}

@Test(arguments: [false, true]) func gpgWindowExplainsSigningScope(hasIntermediary: Bool) {
    func summary(remembersApproval: Bool) -> ApprovalSummary {
        var request = ApprovalSummary(id: UUID(), title: "Allow GPG signing?", credential: "gpg",
            launcher: "ChatGPT", classification: "Local Write", details: "",
            remembersApproval: remembersApproval, canDenyTwoMinutes: false)
        request.signingKeyName = "Humans (default)"
        request.launcherRuntime = .hardened
        request.hasUnendorsedIntermediary = hasIntermediary
        return request
    }

    let request = summary(remembersApproval: true)
    let notice = request.windowNotice ?? ""
    #expect(notice.contains("Humans (default)"))
    #expect(notice.contains("commits or tags in other repositories"))
    #expect(notice.contains("restarts the 5-minute timer"))
    #expect(notice.contains("the same running processes") == hasIntermediary)
    #expect(request.primaryAllowAction == (hasIntermediary ? "allowOnce" : "allowTimed"))
    #expect(request.offersWindowChoice == hasIntermediary)
    #expect(summary(remembersApproval: false).windowNotice == nil)
    #expect(!summary(remembersApproval: false).offersWindowChoice)
    #expect(summary(remembersApproval: false).primaryAllowAction == "allowOnce")
}

@Test func ordinarySSHWindowAlwaysOffersAnExplicitDuration() {
    var summary = ApprovalSummary(id: UUID(), title: "Allow SSH authentication?", credential: "key", launcher: "Test",
        classification: "SSH Authentication", details: "", remembersApproval: true, canDenyTwoMinutes: false)
    summary.sshKeyWindowNotice = "Any host accepting this key"
    for runtime in [LauncherRuntimeRequirement.hardened, .hardenedAllowingLibraryValidationDisabled, .protectedInstallation] {
        summary.launcherRuntime = runtime
        #expect(summary.primaryAllowAction == "allowOnce")
        #expect(summary.offersWindowChoice)
        #expect(summary.windowNotice?.contains("Any host accepting this key") == true)
        #expect(summary.windowNotice?.contains("Each successful matching use restarts the 5-minute timer.") == true)
    }
}

@Test func protectedPathWarningFollowsTheVerifiedIdentity() throws {
    let process = try ProcessExecution.capture(getpid())
    for timed in [false, true] {
        var summary = ApprovalSummary(id: UUID(), title: "Allow?", credential: "work", launcher: "Display name",
            classification: "Read Only", details: "", remembersApproval: timed, canDenyTwoMinutes: false)
        for runtime in [LauncherRuntimeProtection.protectedInstallation, .hardened] {
            summary.describeLauncher(VerifiedLauncher(execution: process, identifier: "tool",
                requirement: "tool", runtime: runtime, name: "Display name"))
            let notice = summary.windowNotice ?? ""
            #expect(notice.contains("A root process can replace") == (runtime == .protectedInstallation))
            if runtime == .protectedInstallation {
                #expect(notice.contains(URL(fileURLWithPath: process.path).lastPathComponent))
                #expect(summary.primaryAllowAction == "allowOnce")
                #expect(summary.offersWindowChoice == timed)
            }
        }
    }
}
