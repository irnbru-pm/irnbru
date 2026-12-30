import AppKit
import IrnBruCore
import IrnBruAuthorization
import IrnBruInstallation
import IrnBruUI
import Synchronization

final class Session: NSObject, EngineService, PackageService, Sendable {
    let connected = Mutex(true)
    private let packagePreparationNotice: @Sendable () -> Void
    private let packageApprovalNotice: @Sendable () -> Void
    private let packageProgress: @Sendable (String) -> Void
    private let cliPackageRequest: Bool
    private let reviewPackageInstall: Bool
    private let installingPackage = Mutex(false)
    private let checkingBottleUpdates = Mutex(false)
    let engine: Engine
    let gpg: GPGService
    let ssh: SSHService
    let cloudGates: [String: ToolApprovals]
    let flyApprovals: ToolApprovals
    let cfApprovals: ToolApprovals
    let gcloudApprovals: ToolApprovals
    let awsApprovals: ToolApprovals
    let approvals: ToolApprovals
    let installation: InstallationClient
    let updates: ToolUpdates
    init(engine: Engine, installation: InstallationClient, approvals: ToolApprovals, awsApprovals: ToolApprovals, gcloudApprovals: ToolApprovals, cfApprovals: ToolApprovals, flyApprovals: ToolApprovals, cloudGates: [String: ToolApprovals] = [:], updates: ToolUpdates, ssh: SSHService, gpg: GPGService, reviewPackageInstall: Bool = false, cliPackageRequest: Bool = false, packageApprovalNotice: @escaping @Sendable () -> Void = {}, packagePreparationNotice: @escaping @Sendable () -> Void = {}, packageProgress: @escaping @Sendable (String) -> Void = { _ in }) { self.cliPackageRequest = cliPackageRequest; self.gpg = gpg;
        self.packageProgress = packageProgress
        self.reviewPackageInstall = reviewPackageInstall
        self.packagePreparationNotice = packagePreparationNotice
        self.packageApprovalNotice = packageApprovalNotice
        self.ssh = ssh
        self.cloudGates = cloudGates; self.flyApprovals = flyApprovals; self.cfApprovals = cfApprovals; self.gcloudApprovals = gcloudApprovals; self.awsApprovals = awsApprovals
        self.engine = engine; self.installation = installation; self.approvals = approvals; self.updates = updates
    }
    @MainActor private func gate(_ tool: String) throws -> ToolApprovals {
        if isSSHAgentGateID(tool) { return try ssh.gate(tool) }
        if tool == "gpg" { return gpg.approvals }
        if let gate = cloudGates[tool] { return gate }
        switch tool { case "gh": return approvals; case "aws": return awsApprovals; case "fly": return flyApprovals; case "cf": return cfApprovals; case "gcloud": return gcloudApprovals; default: throw IPCError.invalidSnapshot }
    }
    func scriptBlessings(reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task { @MainActor in do { reply(try await BlessingService.shared.snapshot(), nil) } catch { reply(nil, error.localizedDescription) } }
    }
    private func scriptRequester() throws -> ProcessExecution {
        guard let connection = NSXPCConnection.current(), connected.withLock({ $0 }) else {
            throw AuthorizationFailure("IrnBru settings disconnected.")
        }
        return try ProcessExecution.capture(connection.processIdentifier)
    }

    private static func inspectRequester(_ process: ProcessExecution, kind: ManagedTarget = .managementApp, seals: RequestSeals = RequestSeals()) async throws -> ExecutionEvidence.Verification {
        try await ExecutionEvidence.inspect(process, requiredTarget: process.path, kind: kind, seals: seals)
    }

    private static func packageRequester(_ process: ProcessExecution?) async -> ExecutionEvidence.Verification? {
        guard let process else { return nil }
        let seals = RequestSeals()
        if let app = try? await inspectRequester(process, seals: seals) { return app }
        return try? await inspectRequester(process, kind: .scriptRunner, seals: seals)
    }

    // Only known package operations reach this path. A scoped script cannot
    // borrow its parent's standing permission to install packages.
    @MainActor private func automaticPackageApproval(_ requester: ExecutionEvidence.Verification?) async throws -> Bool {
        guard reviewPackageInstall, let requester, approvals.gatePreset.allowsPackageChange(from: requester.evidence) else { return false }
        let revision = approvals.packagePolicyRevision
        let context = try await BlessingService.shared.captureContext(for: requester.evidence, ancestorsOnly: true, seals: requester.seals)
        guard !context.scoped else { return false }
        try await requester.revalidate()
        guard connected.withLock({ $0 }), approvals.isAvailable, revision == approvals.packagePolicyRevision else {
            throw InstallError.message("Approval settings changed or requester disconnected.")
        }
        return true
    }

    @MainActor private func callerReview(_ evidence: ExecutionEvidence? = nil) -> CallerReview {
        CallerReview {
            guard self.connected.withLock({ $0 }) else { return false }
            guard let evidence else { return true }
            return (try? evidence.target.validate()) != nil
        }
    }

    func revokeScript(_ path: String, revision: String, reply: @escaping @Sendable (String?) -> Void) {
        let requester = Result { try scriptRequester() }
        Task { @MainActor in do {
            guard path.utf8.count < 4096, let revision = UUID(uuidString: revision) else { throw IPCError.invalidSnapshot }
            let verification = try await Self.inspectRequester(requester.get())
            let evidence = verification.evidence
            try await BlessingService.shared.revoke(path: path, revision: revision, verification: verification, caller: callerReview(evidence)) {
                guard self.connected.withLock({ $0 }) else { throw AuthorizationFailure("IrnBru settings disconnected.") }
            }
            reply(nil)
        } catch { reply(error.localizedDescription) } }
    }
    func gpgState(_ slot: Int, reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task { @MainActor in do { reply(try await gpg.snapshot(slot: slot), nil) } catch { reply(nil, error.localizedDescription) } }
    }
    func changeGPG(_ data: Data, reply: @escaping @Sendable (String?) -> Void) {
        Task { @MainActor in do { try await gpg.change(data); reply(nil) } catch { reply(error.localizedDescription) } }
    }
    func sshState(reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task { @MainActor in do { reply(try await ssh.snapshot(), nil) } catch { reply(nil, error.localizedDescription) } }
    }
    func changeSSH(_ data: Data, reply: @escaping @Sendable (String?) -> Void) {
        Task { @MainActor in do { try await ssh.change(data); reply(nil) } catch { reply(error.localizedDescription) } }
    }
    func toolUpdateState(_ tool: String, reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task { @MainActor in do { _ = try gate(tool); reply(try await updates.snapshot(tool: tool), nil) } catch { reply(nil, error.localizedDescription) } }
    }
    func publishTool(_ tool: String, candidate: String, replacing: String, reply: @escaping @Sendable (String?, String?) -> Void) {
        let process = try? scriptRequester()
        Task { @MainActor in do {
            _ = try gate(tool)
            let requester = await Self.packageRequester(process)
            reply(try await updates.update(candidate: candidate, replacing: replacing, tool: tool, requester: requester?.evidence), nil)
        } catch { reply(nil, error.localizedDescription) } }
    }
    @MainActor private func launcherGate(_ id: String, allowInventory: Bool = false) throws -> ToolApprovals {
        if let owner = launcherGates.first(where: { $0.tool.ownsCredentialGate(id) }) { return owner }
        let target = try gate(id)
        guard allowInventory || !target.tool.hasCredentialGates else {
            throw AuthorizationFailure("Choose a credential before editing launcher access.")
        }
        return target
    }

    func toolApprovalState(_ tool: String, reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task { @MainActor in do { reply(try launcherGate(tool, allowInventory: true).snapshot(for: tool), nil) } catch { reply(nil, error.localizedDescription) } }
    }
    @MainActor private var launcherGates: [ToolApprovals] { [approvals, awsApprovals, gcloudApprovals, cfApprovals, flyApprovals] + Array(cloudGates.values) + ssh.gates.values }

    @MainActor private func applyGateEdit(_ data: Data, tool: String) async throws {
        guard tool != "gpg" else { throw AuthorizationFailure("Use GPG automatic signing assignments.") }
        let target = try launcherGate(tool)
        try await target.editGate(data, for: tool) { id, revision, persistGate in
            var settings = try LauncherSettings.load()
            guard self.connected.withLock({ $0 }), settings.revision == revision, self.launcherGates.allSatisfy(\.isAvailable) else {
                throw AuthorizationFailure("Gate or launcher settings changed or are unavailable. Refresh before removing the launcher.")
            }
            let previous = settings
            settings.removeReference(id, from: tool, hasOtherRule: self.launcherGates.contains { gate in
                gate.policies(in: previous).contains { $0.key != tool && $0.value.launchers[id] != nil }
            })
            try LauncherSettings.store.write(JSONEncoder().encode(settings), account: "settings")
            do { try persistGate() } catch {
                try LauncherSettings.store.write(JSONEncoder().encode(previous), account: "settings")
                throw error
            }
        }
    }

    func editToolGate(_ data: Data, tool: String, reply: @escaping @Sendable (String?) -> Void) {
        Task { @MainActor in do { try await applyGateEdit(data, tool: tool); reply(nil) } catch { reply(error.localizedDescription) } }
    }
    func decideToolApproval(_ id: String, tool: String, action: String, configuration: Data?, reply: @escaping @Sendable (String?) -> Void) {
        Task { @MainActor in do {
            guard let id = UUID(uuidString: id) else { throw IPCError.invalidSnapshot }
            try await gate(tool).decide(id: id, action: action, configuration: configuration); reply(nil)
        } catch { reply(error.localizedDescription) } }
    }
    func controlToolTemporary(_ id: String, tool: String, action: String, reply: @escaping @Sendable (String?) -> Void) {
        Task { @MainActor in do {
            guard let id = UUID(uuidString: id) else { throw IPCError.invalidSnapshot }
            try gate(tool).controlTemporary(id, action: action); reply(nil)
        } catch { reply(error.localizedDescription) } }
    }
    func addKeyringEntry(_ service: String, account: String, value: String, reply: @escaping @Sendable (String?) -> Void) {
        Task { @MainActor in
            do {
                let executable = try SignedCLIPackage.keyring.executable
                guard let entry = KeyringEntry(service: service, account: account) else {
                    throw AuthorizationFailure("Install Keyring and enter a valid service and account.")
                }
                try await approvals.authenticate()
                guard try SignedCLIPackage.keyring.executable == executable else { throw AuthorizationFailure("Keyring installation changed.") }
                try entry.add(value)
                reply(nil)
            } catch { reply(error.localizedDescription) }
        }
    }
    func keyringSummaries(reply: @escaping @Sendable (Data?, String?) -> Void) {
        do { reply(try JSONEncoder().encode(VaultStore.CredentialService.keyring.store.secretSummaries()), nil) }
        catch { reply(nil, error.localizedDescription) }
    }
    @MainActor private func launcherSnapshot() throws -> LauncherSettingsSnapshot {
        let settings = try LauncherSettings.loadUpgradingSelections()
        var gateNames: [String: Set<String>] = [:]
        var known: [String: String] = [:]
        var paths: [String: String] = [:]
        var legacyLibraries: Set<String> = []
        var legacy: Set<String> = []
        for gate in launcherGates {
            for (scope, policy) in gate.policies(in: settings) {
                let profile = scope.dropFirst(gate.tool.rawValue.count + 1)
                let name = ssh.gateName(for: gate) ?? (gate.tool.hasCredentialGates ? "\(gate.tool.title) (\(profile))" : gate.tool.title)
                for id in policy.includingEnrollments(in: settings, gate: scope).launchers.keys {
                    gateNames[id, default: []].insert(name)
                }
                for (id, rule) in policy.launchers {
                    known[id] = gate.launcherNames[id] ?? known[id] ?? id
                    if rule.runtime == .hardenedAllowingLibraryValidationDisabled { legacyLibraries.insert(id) }
                    if rule.allowDetachedProcesses { legacy.insert(id) }
                }
            }
            paths.merge(gate.launcherPaths) { _, path in path }
        }
        var snapshot = LauncherSettingsSnapshot(settings: settings, known: known, legacyDetached: legacy)
        snapshot.gateNamesByLauncher = gateNames
        snapshot.observedPaths = paths; snapshot.legacyLibraries = legacyLibraries
        return snapshot
    }

    func launcherSettings(reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task { @MainActor in do {
            reply(try JSONEncoder().encode(launcherSnapshot()), nil)
        } catch { reply(nil, error.localizedDescription) } }
    }

    func removeScriptEndorsement(_ path: String, revision: String, launcher: String, reply: @escaping @Sendable (String?) -> Void) {
        let requester = Result { try scriptRequester() }
        Task { @MainActor in do {
            guard path.utf8.count < 4096, let revision = UUID(uuidString: revision) else { throw IPCError.invalidSnapshot }
            let verification = try await Self.inspectRequester(requester.get())
            let evidence = verification.evidence
            try await BlessingService.shared.updateEndorsement(path: path, revision: revision, launcher: launcher, name: launcher,
                                                              runtime: nil, verification: verification, caller: callerReview(evidence)) {
                guard self.connected.withLock({ $0 }) else { throw AuthorizationFailure("IrnBru settings disconnected.") }
            }
            reply(nil)
        } catch { reply(error.localizedDescription) } }
    }

    func endorseScript(_ path: String, revision: String, launcher: String, runtime: String, reply: @escaping @Sendable (String?) -> Void) {
        let requester = Result { try scriptRequester() }
        Task { @MainActor in do {
            guard path.utf8.count < 4096, let revision = UUID(uuidString: revision),
                  let runtime = LauncherRuntimeRequirement(rawValue: runtime) else { throw IPCError.invalidSnapshot }
            let snapshot = try launcherSnapshot()
            guard let name = snapshot.launcherNames[launcher], snapshot.scriptRuntime(for: launcher) == runtime else {
                throw AuthorizationFailure("Choose an available Verified Launcher.")
            }
            let verification = try await Self.inspectRequester(requester.get())
            let evidence = verification.evidence
            try await BlessingService.shared.updateEndorsement(path: path, revision: revision, launcher: launcher, name: name, runtime: runtime, verification: verification, caller: callerReview(evidence)) {
                let current = try self.launcherSnapshot()
                guard self.connected.withLock({ $0 }), current.settings.revision == snapshot.settings.revision,
                      current.launcherNames[launcher] == name, current.scriptRuntime(for: launcher) == runtime else {
                    throw AuthorizationFailure("Launcher settings changed. Review the launcher again.")
                }
            }
            reply(nil)
        } catch { reply(error.localizedDescription) } }
    }

    func setLauncherSettings(_ data: Data, reply: @escaping @Sendable (String?) -> Void) {
        Task { @MainActor in do {
            guard data.count <= 1024 * 1024 else { throw IPCError.invalidSnapshot }
            var next = try JSONDecoder().decode(LauncherSettings.self, from: data)
            let auth = approvals.currentRevision
            try await approvals.authenticate()
            let previous = try LauncherSettings.load()
            guard connected.withLock({ $0 }), auth == approvals.currentRevision,
                  previous.revision == next.revision else {
                throw AuthorizationFailure("Launcher settings changed. Review the current settings.")
            }
            guard next.launchers.values.allSatisfy({ prefs in
                prefs.automaticSigningSlot.map { self.gpg.hasSigningKey($0) } ?? true
            }) else { throw AuthorizationFailure("Choose an existing GPG signing key.") }
            try next.validateIntermediaryEdit(from: previous)
            try next.captureEnrollmentPolicies(previous: previous) { reference in
                let target = try launcherGate(reference)
                guard target.isAvailable else { throw AuthorizationFailure("Gate policy is unavailable.") }
                return target.policy(for: reference).defaultRule
            }
            for gate in launcherGates {
                for (id, policy) in gate.policies(in: next) {
                    try policy.includingEnrollments(in: next, gate: id).validate()
                }
            }
            next.revision = UUID()
            try LauncherSettings.store.write(JSONEncoder().encode(next), account: "settings")
            for gate in launcherGates + [gpg.approvals] { gate.closeApprovalWindows() }
            reply(nil)
        } catch { reply(error.localizedDescription) } }
    }

    func keychainDefaults(reply: @escaping @Sendable (Data?, String?, String?) -> Void) {
        Task { @MainActor in do { reply(try JSONEncoder().encode(KeychainDefaults.load()), approvals.currentRevision.uuidString, nil) } catch { reply(nil, nil, error.localizedDescription) } }
    }
    func setKeychainDefaults(_ data: Data, requireTouchID: Bool, approvalRevision: String?, reply: @escaping @Sendable (String?) -> Void) {
        Task { @MainActor in do {
            guard data.count <= 4096 else { throw IPCError.invalidSnapshot }
            var next = try JSONDecoder().decode(KeychainDefaults.self, from: data)
            let current = try KeychainDefaults.load()
            guard next.revision == current.revision else { throw AuthorizationFailure("Keychain defaults changed. Refresh and try again.") }
            let authenticationRevision = approvals.currentRevision
            @MainActor func validateSave() throws {
                guard connected.withLock({ $0 }), approvals.currentRevision == authenticationRevision,
                      try KeychainDefaults.load() == current else { throw AuthorizationFailure("Keychain defaults or authentication settings changed.") }
            }
            if let approvalRevision, UUID(uuidString: approvalRevision) != authenticationRevision {
                throw AuthorizationFailure("Approval settings changed. Try again.")
            }
            if approvalRevision != nil, requireTouchID != approvals.requiresTouchID {
                let reason = requireTouchID
                    ? "Save your IrnBru settings and require Touch ID for future approvals."
                    : "Save your IrnBru settings and turn off Touch ID for future approvals."
                try await approvals.setTouchID(requireTouchID, revision: authenticationRevision, reason: reason, beforeSave: validateSave)
            } else {
                try await approvals.authenticate(reason: "Save your IrnBru approval and Keychain settings.")
                try validateSave()
            }
            next.revision = UUID()
            try KeychainDefaults.store.write(JSONEncoder().encode(next), account: "defaults")
            for gate in launcherGates + [gpg.approvals] { gate.setApprovalPreferences(next) }
            reply(nil)
        } catch { reply(error.localizedDescription) } }
    }
    // The app supplies tool and profile identifiers only. Source paths, destination and
    // both approval decisions belong to the helper. No credentials cross XPC.
    func migrateToolCredentials(_ tool: String, ssoProfile: String?, reply: @escaping @Sendable (CredentialMigrationResult, String?, String?) -> Void) {
        guard let package = ManagedPackage(rawValue: tool), let process = try? scriptRequester() else {
            reply(.failed, nil, "Open IrnBru to migrate credentials.")
            return
        }
        Task { @MainActor in do {
            let source: String
            var reviewedProject: String?
            let sso: AWSSSOProfile?
            let title: String
            if let ssoProfile {
                guard package == .aws else { throw IPCError.invalidSnapshot }
                let config = try AWSProfiles.read(NSHomeDirectory() + "/.aws/config")
                guard let profile = try AWSProfileChain.parse(config, selectedProfile: ssoProfile).sso else {
                    throw AuthorizationFailure("AWS SSO profile changed. Review your AWS configuration.")
                }
                sso = profile
                title = "AWS SSO"
                source = "the cached AWS SSO session for ‘\(profile.sessionName)’ (\(profile.startURL), \(profile.region))"
            } else {
                sso = nil
                title = package.name
                switch package {
                case .az:
                    _ = try SignedCLIPackage.az.executable
                    source = "the entire AzureCloud CLI user cache (all accounts and tenants) and subscription selections from ~/.azure"
                case .doctl:
                    _ = try SignedCLIPackage.doctl.executable
                    source = "the default DigitalOcean context and its renewal credentials from the doctl configuration"
                case .cf:
                    _ = try SignedCLIPackage.cf.executable
                    source = "the default Cloudflare CLI OAuth profile from config/default.json"
                case .hog:
                    _ = try SignedCLIPackage.hog.executable
                    let project = try CloudLoginMigration.postHogProject(home: NSHomeDirectory())
                    reviewedProject = project
                    source = "the PostHog CLI Keychain item and project settings for \(project)"
                case .aws: source = "all supported access key pairs in ~/.aws/config and ~/.aws/credentials"
                case .gh: source = "the configured GitHub CLI accounts in hosts.yml and macOS Keychain. macOS may ask for access"
                case .fly:
                    _ = try SignedCLIPackage.fly.executable
                    source = "the Fly account token and original login time from ~/.fly/config.yml"
                case .supabase:
                    _ = try SignedCLIPackage.supabase.executable
                    source = "the default Supabase CLI login from Keychain and ~/.supabase/access-token. If Keychain holds the login, macOS may ask for your login Keychain password to let the system security tool read it"
                case .firebase:
                    _ = try SignedCLIPackage.firebase.executable
                    source = "all Firebase CLI accounts and project selections from ~/.config/configstore/firebase-tools.json"
                case .vercel:
                    _ = try SignedCLIPackage.vercel.executable
                    source = "the Vercel login from ~/Library/Application Support/com.vercel.cli/auth.json"
                case .railway:
                    _ = try SignedCLIPackage.railway.executable
                    source = "the production Railway login from ~/.railway/config.json and project links if IrnBru has no Railway settings yet"
                case .gcloud:
                    _ = try SignedCLIPackage.gcloud.executable
                    source = "all supported Google Cloud user logins in ~/.config/gcloud/credentials.db"
                default: throw IPCError.invalidSnapshot
                }
            }
            let requester = try await Self.inspectRequester(process)
            let revision = approvals.currentRevision
            let current = { @MainActor in
                self.connected.withLock { $0 } && self.approvals.isAvailable && self.approvals.currentRevision == revision
            }
            guard current(), !PackageReview.reviewing else { throw AuthorizationFailure("Finish the current approval and retry.") }
            PackageReview.reviewing = true
            defer { PackageReview.reviewing = false }
            let window = ApprovalConfirmation(title: "Import \(title) Credentials?",
                details: "Copy \(source). Existing IrnBru credentials will never be replaced. Removing local copies is a separate choice.",
                confirm: "Import", defaultToCancel: true,
                context: ApprovalLayout.packageRequester(requester.evidence, width: ApprovalLayout.compactWidth))
            let response = try await PackageReview.present(window, authentication: approvals, willPresent: packageApprovalNotice, isCurrent: current)
            guard response == .alertFirstButtonReturn, current() else {
                reply(.failed, nil, "Import canceled.")
                return
            }
            var removed = false
            let cleanup = { @MainActor in
                guard current() else { return false }
                let details: String
                switch package {
                case .gh:
                    details = "Remove the imported tokens from hosts.yml and the matching original GitHub CLI items from your login Keychain. This can sign other tools out."
                case .gcloud:
                    details = "Remove migrated accounts from Google Cloud’s local databases and legacy files. Redact recognizable access, refresh and ID tokens in Google Cloud logs, including older logins. Other log text stays in place."
                case .az:
                    details = "Clear the entire original Azure CLI user cache, including all imported tenants. Subscription settings and service principals stay in place."
                case .doctl:
                    details = "Remove the default doctl access and refresh tokens. Named contexts stay in place."
                case .cf:
                    details = "Clear the original default Cloudflare CLI OAuth profile. Encrypted and named profiles stay in place."
                case .hog:
                    details = "Remove the matching PostHog CLI project login and its original Keychain item."
                case .fly:
                    details = "Remove the account token from ~/.fly/config.yml. Other Fly settings stay in place."
                case .firebase:
                    details = "Remove all imported Firebase CLI accounts. Project settings and Google application default credentials stay in place."
                case .vercel:
                    details = "Remove the default Vercel login from auth.json. Team and project settings stay in place."
                case .supabase:
                    details = "Remove matching default Supabase CLI Keychain items and the fallback token file. Project passwords stay in place."
                case .railway:
                    details = "Remove the production login tokens from ~/.railway/config.json. Project links and other settings stay in place."
                case .aws where sso != nil:
                    details = "Remove the selected session file. Other AWS tools may need to sign in again. Your profiles stay in place."
                default:
                    details = "Remove matching access keys from the local AWS profile files. Other tools may lose access."
                }
                let panel = ApprovalConfirmation(title: "Remove Local Copies for \(title)?",
                    details: "IrnBru verified the protected copies in Keychain. " + details,
                    confirm: "Remove Local Copies", cancel: "Keep Originals", defaultToCancel: true, destructive: true)
                NSApp.activate()
                defer { panel.orderOut(nil) }
                removed = NSApp.runModal(for: panel) == .alertFirstButtonReturn && current()
                return removed
            }
            if let sso {
                guard let deleted = try AWSSessionImport.migrate(profile: sso, confirmCleanup: cleanup) else {
                    reply(.signInOnFirstUse, nil, nil)
                    return
                }
                let warning = AWSSessionImport.audit(profile: sso, removed: deleted) {
                    guard current() else { return false }
                    let panel = ApprovalConfirmation(title: "Remove Duplicate AWS Registration?",
                        details: "The same client registration is in IrnBru’s Keychain. No other cached AWS SSO session uses it. Removing the local copy may require other tools to register again.",
                        confirm: "Remove Registration", cancel: "Keep Registration", defaultToCancel: true, destructive: true)
                    NSApp.activate()
                    defer { panel.orderOut(nil) }
                    return NSApp.runModal(for: panel) == .alertFirstButtonReturn && current()
                }
                reply(deleted ? .removed : .kept, warning, nil)
                return
            }
            let warning: String?
            switch package {
            case .aws:
                try HomebrewCredentialMigration.moveAWS(confirmCleanup: cleanup)
                warning = HomebrewCredentialMigration.auditAWSKeys()
            case .fly, .railway, .supabase, .firebase, .vercel, .az, .doctl, .cf, .hog:
                guard let provider = CloudLoginMigration(rawValue: package.rawValue),
                      let target = SignedCLIPackage(rawValue: package.rawValue) else { throw IPCError.invalidSnapshot }
                _ = try target.executable
                let policy = try gate(package.rawValue)
                warning = try provider.migrate(reviewedProject: reviewedProject, didSave: { policy.closeApprovalWindows() }, confirmCleanup: cleanup)
            case .gh: warning = try HomebrewCredentialMigration.moveGitHub(confirmCleanup: cleanup)
            case .gcloud: warning = try HomebrewCredentialMigration.moveGcloud(confirmCleanup: cleanup)
            default: throw IPCError.invalidSnapshot
            }
            reply(removed ? .removed : .kept, warning, nil)
        } catch { reply(.failed, nil, error.localizedDescription) } }
    }

    func awsProfiles(reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task { @MainActor in do { reply(try await awsApprovals.awsProfiles(), nil) } catch { reply(nil, error.localizedDescription) } }
    }
    func importAWSProfile(_ profile: String, digest: String, reply: @escaping @Sendable (String?) -> Void) {
        Task { @MainActor in do { try await awsApprovals.importAWS(profile: profile, digest: digest); reply(nil) } catch { reply(error.localizedDescription) } }
    }
    func deleteAWSCredential(_ profile: String, reply: @escaping @Sendable (String?) -> Void) {
        Task { @MainActor in do { try await awsApprovals.deleteAWS(profile: profile); reply(nil) } catch { reply(error.localizedDescription) } }
    }
    func saveAWSCredential(_ value: Data, profile: String, reply: @escaping @Sendable (String?) -> Void) {
        Task { @MainActor in do {
            guard value.count <= 16384, let text = String(data: value, encoding: .utf8) else { throw IPCError.invalidSnapshot }
            try await awsApprovals.storeAWS(text, profile: profile); reply(nil)
        } catch { reply(error.localizedDescription) } }
    }
    func updateState(reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task { @MainActor in do { reply(try await updates.snapshot(), nil) } catch { reply(nil, error.localizedDescription) } }
    }
    func configureUpdates(_ data: Data, expected: String, reply: @escaping @Sendable (String?) -> Void) {
        Task { @MainActor in
            do {
                guard let revision = UUID(uuidString: expected) else { throw IPCError.invalidSnapshot }
                try await updates.configure(data, expected: revision); reply(nil)
            } catch { reply(error.localizedDescription) }
        }
    }
    func updateGH(candidate: String, replacing: String, reply: @escaping @Sendable (String?, String?) -> Void) {
        let process = try? scriptRequester()
        Task { @MainActor in do {
            let requester = await Self.packageRequester(process)
            reply(try await updates.update(candidate: candidate, replacing: replacing, requester: requester?.evidence), nil)
        } catch { reply(nil, error.localizedDescription) } }
    }
    func editGate(_ data: Data, reply: @escaping @Sendable (String?) -> Void) {
        Task { @MainActor in
            do { try await applyGateEdit(data, tool: "gh"); reply(nil) } catch { reply(error.localizedDescription) }
        }
    }
    func approvalRequiresTouchID(reply: @escaping @Sendable (Bool) -> Void) {
        Task { @MainActor in reply(approvals.requiresTouchID) }
    }
    func setApprovalTouchID(_ enabled: Bool, revision: String, reply: @escaping @Sendable (String?) -> Void) {
        Task { @MainActor in
            do {
                guard let revision = UUID(uuidString: revision) else { throw IPCError.invalidSnapshot }
                try await approvals.setTouchID(enabled, revision: revision); reply(nil)
            } catch { reply(error.localizedDescription) }
        }
    }
    func controlTemporary(_ id: String, action: String, reply: @escaping @Sendable (String?) -> Void) {
        Task { @MainActor in
            do {
                guard let id = UUID(uuidString: id) else { throw IPCError.invalidSnapshot }
                try approvals.controlTemporary(id, action: action); reply(nil)
            } catch { reply(error.localizedDescription) }
        }
    }
    func approvalState(reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task { @MainActor in
            do { reply(try approvals.snapshot(), nil) } catch { reply(nil, error.localizedDescription) }
        }
    }
    func decideApproval(_ id: String, action: String, configuration: Data?, reply: @escaping @Sendable (String?) -> Void) {
        Task { @MainActor in
            do {
                guard let id = UUID(uuidString: id), (configuration?.count ?? 0) <= 128 * 1024 else { reply("Invalid approval command."); return }
                try await approvals.decide(id: id, action: action, configuration: configuration)
                reply(nil)
            } catch { reply(error.localizedDescription) }
        }
    }
    func packageInstallationState(_ package: String, reply: @escaping @Sendable (Data?, String?) -> Void) {
        guard let package = ManagedPackage(rawValue: package) else { reply(nil, "Unsupported package."); return }
        Task { do { reply(try JSONEncoder().encode(await installation.state(tool: package.rawValue)), nil) }
               catch { reply(nil, error.localizedDescription) } }
    }
    func packageSnapshot(refresh: Bool, reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task { @MainActor in
            let cache = PackageSnapshotCache.shared
            if refresh { await ToolReleases.shared.invalidate() }
            cache.refresh(force: refresh)
            do { reply(try JSONEncoder().encode(cache.snapshot), nil) }
            catch { reply(nil, error.localizedDescription) }
        }
    }
    func planPackages(_ arguments: Data, reply: @escaping @Sendable (Data?, String?) -> Void) {
        guard cliPackageRequest, arguments.count <= 65536,
              let args = try? JSONDecoder().decode([String].self, from: arguments),
              let command = args.first,
              ["install", "upgrade", "uninstall", "cleanup", "outdated", "list", "--prefix", "plan"].contains(command),
              args.count <= 2050, args.allSatisfy({ !$0.contains("\0") }) else {
            reply(nil, "Invalid package planning request.")
            return
        }
        Task { @MainActor in
            do { reply(try await HomebrewUpdates.plan(args, updates: updates), nil) }
            catch { reply(nil, error.localizedDescription) }
        }
    }

    func checkBottleUpdates(reply: @escaping @Sendable (Data?, String?) -> Void) {
        guard checkingBottleUpdates.withLock({ busy in if busy { return false }; busy = true; return true }) else {
            reply(nil, "An update check is already running."); return
        }
        Task {
            defer { checkingBottleUpdates.withLock { $0 = false } }
            do { reply(try await HomebrewUpdates.check(), nil) }
            catch { reply(nil, error.localizedDescription) }
        }
    }
    @MainActor private func servicePackages() async throws -> [FormulaServices.Package] {
        let client = BottleInstallationClient()
        defer { client.close() }
        return try FormulaServices.packages(await client.inventory())
    }

    @MainActor private func listedServicePackages() async throws -> [FormulaServices.Package] {
        let cache = PackageSnapshotCache.shared
        cache.refresh()
        if !cache.snapshot.refreshing, cache.snapshot.errors["inventory"] == nil, let inventory = cache.snapshot.inventory {
            return try FormulaServices.packages(inventory)
        }
        return try await servicePackages()
    }

    func formulaServices(reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task { do {
            let packages = try await listedServicePackages()
            let rows = try await FormulaServices.shared.rows(packages)
            reply(try JSONEncoder().encode(rows), nil)
        } catch { reply(nil, error.localizedDescription) } }
    }

    func changeFormulaService(_ name: String, action raw: String, reply: @escaping @Sendable (String?, String?) -> Void) {
        guard let action = FormulaServiceAction(rawValue: raw), BottlePlan.validName(name) else {
            reply(nil, "Invalid service request."); return
        }
        let requesterProcess = try? scriptRequester()
        Task { @MainActor in
            let requester = await Self.packageRequester(requesterProcess)
            let manager = FormulaServices.shared
            do { try await manager.reserve(name) } catch { reply(nil, error.localizedDescription); return }
            let result: Result<String, Error>
            do {
                let package = try await servicePackages().first { $0.name == name }
                if action != .stop {
                    guard let service = try package?.definition() else { throw InstallError.message("No installed service definition for " + name) }
                    if let field = service.unsupported { throw InstallError.message("Unsupported service field: " + field) }
                }
                let revision = approvals.currentRevision
                let current = { @MainActor in
                    self.connected.withLock { $0 } && self.approvals.isAvailable && self.approvals.currentRevision == revision
                }
                guard current(), !PackageReview.reviewing else { throw InstallError.message("Service review unavailable.") }
                PackageReview.reviewing = true
                defer { PackageReview.reviewing = false }
                let details = switch action {
                case .stop: "Stop the service now and remove its login registration."
                case .run: "Run the service in your current login session."
                case .start, .restart: "Run the service now and register it to start at future logins."
                }
                let window = ApprovalConfirmation(title: action.title + " — " + name,
                    details: details + (package.map { "\n\n" + $0.path } ?? ""), confirm: action.title,
                    context: ApprovalLayout.packageRequester(requester?.evidence, width: ApprovalLayout.compactWidth) ?? ApprovalLayout.section("Unverified requester"))
                let response = try await PackageReview.present(window, authentication: approvals, willPresent: packageApprovalNotice, isCurrent: current)
                try PackageReview.checkResponse(response, isCurrent: current(), kind: .service)
                let reviewed = try await servicePackages().first { $0.name == name }
                guard current(), reviewed == package else { throw InstallError.message("Service changed during review. Retry the request.") }
                try await manager.change(action, name: name, package: reviewed)
                result = .success("Updated service " + name + ".")
            } catch { result = .failure(error) }
            await manager.release(name)
            switch result {
            case .success(let message): reply(message, nil)
            case .failure(let error): reply(nil, error.localizedDescription)
            }
        }
    }

    func bottleInventory(reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task { @MainActor in
            let client = BottleInstallationClient(); defer { client.close() }
            do { reply(try await client.inventory(), nil) } catch { reply(nil, error.localizedDescription) }
        }
    }
    func keepPackageListed(_ name: String, reply: @escaping @Sendable (String?, String?) -> Void) {
        guard BottlePlan.validName(name), connected.withLock({ $0 }) else { reply(nil, "Invalid package request."); return }
        Task { @MainActor in
            let client = BottleInstallationClient()
            defer { client.close(); PackageSnapshotCache.shared.changed() }
            do { reply(try await client.keepListed(name), nil) }
            catch { reply(nil, error.localizedDescription) }
        }
    }
    func installBottleWithProgress(_ name: String, reply: @escaping @Sendable (String?, String?) -> Void) {
        changeBottle(name, upgrading: false, showProgressWindow: true, reply: reply)
    }
    func migrateHomebrewPackages(_ names: String, reply: @escaping @Sendable (String?, String?) -> Void) {
        changeBottle(names, upgrading: false, migration: true, reply: reply)
    }

    func installBottle(_ name: String, reply: @escaping @Sendable (String?, String?) -> Void) {
        if name.hasPrefix("npm:") || name.hasPrefix("uv:") || name.hasPrefix("go:") || name.hasPrefix("cargo:") || name.hasPrefix("rustup:") {
            do {
                guard let package = try PreparedPackage(wire: name) else { throw InstallError.message("Invalid package request.") }
                changeBottle(package.storeName, upgrading: false, packageRequest: name, reply: reply)
            } catch { reply(nil, error.localizedDescription) }
            return
        }
        if !reviewPackageInstall, let package = ManagedPackage(installName: name), package.candidate != nil {
            installLatest(package, reply: reply)
            return
        }
        changeBottle(name, upgrading: false, reply: reply)
    }
    func managedPackageState(_ tool: String, reply: @escaping @Sendable (Data?, String?) -> Void) {
        guard ["gh", "aws", "gcloud", "cf", "fly", "az", "doctl", "vercel", "firebase", "hog", "supabase", "railway", "keyring"].contains(tool) else { reply(nil, "Unknown managed package."); return }
        Task { @MainActor in do { reply(try await updates.snapshot(tool: tool, installedOnly: true), nil) } catch { reply(nil, error.localizedDescription) } }
    }
    func upgradeManagedPackage(_ tool: String, allowRunning: Bool, reply: @escaping @Sendable (String?, String?) -> Void) {
        guard ["gh", "aws", "gcloud", "cf", "fly", "az", "doctl", "vercel", "firebase", "hog", "supabase", "railway", "keyring"].contains(tool),
              installingPackage.withLock({ busy in if busy { return false }; busy = true; return true }) else {
            reply(nil, "Unknown managed package or installation already in progress."); return
        }
        let requesterProcess = try? scriptRequester()
        Task { @MainActor in
            defer { installingPackage.withLock { $0 = false } }
            do {
                guard approvals.isAvailable, connected.withLock({ $0 }) else { throw InstallError.message("Approval service unavailable or requester disconnected.") }
                let state = try JSONDecoder().decode(UpdateSnapshot.self, from: await updates.snapshot(tool: tool)).installation
                if let error = state.discoveryError, !state.updateAvailable { throw InstallError.message(error) }
                guard let installed = state.installed, state.updateAvailable else { reply("\(tool) is already current.", nil); return }
                let revision = approvals.currentRevision
                let caller = callerReview()
                caller.begin("Upgrade " + tool)
                defer { caller.finish() }
                let requester = await Self.packageRequester(requesterProcess)
                if let package = ManagedPackage(rawValue: tool) { try package.validate(state.candidate) }
                let automatic = try await automaticPackageApproval(requester)
                if !automatic {
                    try await PackageReview.confirmManagedUpgrade(tool: tool, state: state, requester: requester?.evidence, authentication: approvals, willPresent: packageApprovalNotice) {
                        self.connected.withLock { $0 } && self.approvals.isAvailable && revision == self.approvals.currentRevision
                    }
                }
                guard connected.withLock({ $0 }), approvals.isAvailable, revision == approvals.currentRevision else {
                    throw InstallError.message("Approval settings changed or requester disconnected.")
                }
                try caller.accept()
                let result = try await updates.update(candidate: state.candidate.digest, replacing: installed.digest, tool: tool, allowRunning: cliPackageRequest ? allowRunning : nil, foreground: !reviewPackageInstall, requester: requester?.evidence, progress: packageProgress)
                ApprovalCounts.shared.record(automatic ? .automaticApproval : .manualApproval)
                reply(result, nil)
            } catch { reply(nil, error.localizedDescription) }
        }
    }
    func upgradePackages(_ request: Data, reply: @escaping @Sendable (String?, String?) -> Void) {
        guard request.count <= 128 * 1024,
              let targets = try? JSONDecoder().decode([PackageUpgrade].self, from: request), !targets.isEmpty else {
            reply(nil, "Invalid upgrade request."); return
        }
        var bottles: [String] = []
        var tools: [ManagedPackage: (candidate: String, replacing: String)] = [:]
        for target in targets {
            switch target {
            case .bottle(let name):
                guard BottlePlan.validName(name) else { reply(nil, "Invalid bottle name."); return }
                bottles.append(name)
            case .tool(let name, let candidate, let replacing):
                guard let package = ManagedPackage(rawValue: name), package.candidate != nil, Catalog.validDigest(candidate),
                      Catalog.validDigest(replacing), tools[package] == nil else {
                    reply(nil, "Invalid managed upgrade or changed candidate."); return
                }
                tools[package] = (candidate, replacing)
            }
        }
        changeBottle(bottles.joined(separator: "\n"), upgrading: true, showProgressWindow: true, toolUpgrades: tools, reply: reply)
    }
    func upgradeBatch(_ request: Data, allowRunning: Bool, reply: @escaping @Sendable (String?, String?) -> Void) {
        guard let targets = CLIUpgradeBatch(request) else { reply(nil, "Invalid upgrade batch."); return }
        changeBottle(targets.bottles.joined(separator: "\n"), upgrading: true, allowRunning: allowRunning,
                     requestedTools: Set(targets.tools), reply: reply)
    }
    func upgradeBottle(_ name: String, allowRunning: Bool, reply: @escaping @Sendable (String?, String?) -> Void) {
        changeBottle(name, upgrading: true, allowRunning: allowRunning, reply: reply)
    }
    func cleanupPackages(_ names: String, reply: @escaping @Sendable (String?, String?) -> Void) {
        changeBottle(names, upgrading: false, removing: true, cleaning: true, reply: reply)
    }
    func uninstallPackages(_ names: String, reply: @escaping @Sendable (String?, String?) -> Void) {
        changeBottle(names, upgrading: false, removing: true, reply: reply)
    }
    private func changeBottle(_ name: String, upgrading: Bool, allowRunning: Bool = false, removing: Bool = false, cleaning: Bool = false, showProgressWindow: Bool = false, packageRequest: String? = nil, toolUpgrades: [ManagedPackage: (candidate: String, replacing: String)] = [:],
                              requestedTools: Set<ManagedPackage> = [], migration: Bool = false, reply: @escaping @Sendable (String?, String?) -> Void) {
        guard name.utf8.count <= 8192 else { reply(nil, "Package request is too large."); return }
        let requesterProcess = try? scriptRequester()
        var seen = Set<String>()
        let items = name.isEmpty && (cleaning || !toolUpgrades.isEmpty || !requestedTools.isEmpty) ? [] : name.components(separatedBy: "\n")
        let installing = !upgrading && !removing
        let names = items.map { item in
            installing ? (ManagedPackage(installName: item)?.packageName ?? item) : item
        }.filter { !installing || seen.insert($0).inserted }
        let managed = installing ? names.compactMap(ManagedPackage.init(installName:)).filter { $0.candidate != nil } : ManagedPackage.allCases.filter { toolUpgrades[$0] != nil || requestedTools.contains($0) }
        let managedNames = Set(managed.map(\.packageName))
        let requestedBottles = installing ? names.filter { !managedNames.contains($0) } : names
        let conflictingPair = managedNames.contains("cloudflare-cli") && requestedBottles.contains("cf")
        let bottles = conflictingPair ? requestedBottles.filter { $0 != "cf" } : requestedBottles
        guard !removing || items.count <= 32,
              (removing || upgrading || reviewPackageInstall || name == "jq"),
              names.allSatisfy(BottlePlan.validName), (removing || !bottles.contains("gh")),
              installingPackage.withLock({ busy in if busy { return false }; busy = true; return true }) else {
            reply(nil, "Invalid bottle request or installation already in progress."); return
        }
        Task { @MainActor in
            defer { installingPackage.withLock { $0 = false } }
            let packageRevision = approvals.packagePolicyRevision
            let requester = await Self.packageRequester(requesterProcess)
            let client = BottleInstallationClient()
            let operation: PackageOperationWindow
            do {
                let subjects = if let packageRequest, let package = try PreparedPackage(wire: packageRequest) {
                    [package.displayName]
                } else {
                    upgrading ? names + managed.map(\.name) : names
                }
                if installing, let formula = SandboxedFormula.qualifiedName(for: name) {
                    if PackageReview.reviewing { packageProgress("Waiting to review \(formula)…") }
                    operation = try await PackageReview.enqueueTap { [self] in
                        guard connected.withLock({ $0 }), approvals.isAvailable else { throw InstallError.canceled }
                        return try PackageOperationWindow(name: formula, action: "Install",
                            approvalOnly: reviewPackageInstall && !showProgressWindow,
                            requester: requester?.evidence, cancel: { client.close() })
                    }
                } else {
                    let subject = !removing && subjects.count > 1 ? "\(subjects.count) packages" : subjects.joined(separator: ", ")
                    operation = try PackageOperationWindow(name: cleaning && subjects.isEmpty ? "Inactive Versions" : subject,
                        action: cleaning ? "Clean Up" : removing ? "Uninstall" : upgrading ? "Upgrade" : "Install",
                        approvalOnly: reviewPackageInstall && !showProgressWindow,
                        requester: requester?.evidence, cancel: { client.close() })
                }
            } catch { reply(nil, error.localizedDescription); client.close(); return }
            var results: [String] = [], failures: [String] = []
            var completed = Set<String>(), unchanged = Set<String>()
            let caller = callerReview()
            defer { caller.finish() }
            var approvalRevision: UUID?
            let monitor = Task { @MainActor in
                while !Task.isCancelled {
                    if !connected.withLock({ $0 }) || !approvals.isAvailable ||
                        packageRevision != approvals.packagePolicyRevision ||
                        (approvalRevision != nil && approvalRevision != approvals.currentRevision) {
                        try? caller.validate()
                        client.close(); operation.fail("Requester disconnected or approval settings changed."); return
                    }
                    do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                }
            }
            defer { monitor.cancel(); client.close(); PackageSnapshotCache.shared.changed() }
            do {
                guard approvals.isAvailable, connected.withLock({ $0 }) else { throw InstallError.message("Approval service unavailable or requester disconnected.") }
                packageProgress("Checking installed packages…")
                client.onProgress = { [weak operation, packageProgress] message in
                    operation?.progress(message)
                    packageProgress(message)
                }
                let batch = !removing && packageRequest == nil && requestedBottles.count + managed.count > 1
                var candidates: [ManagedPackage] = []
                var replacements = toolUpgrades
                var catalogs: [ManagedPackage: Catalog] = [:]
                if conflictingPair {
                    failures += ["Skipped cf — conflicts with cloudflare-cli.", "Skipped cloudflare-cli — conflicts with cf."]
                }
                for package in managed {
                    if conflictingPair && package.packageName == "cloudflare-cli" { continue }
                    do {
                        let state = try await installation.state(tool: package.rawValue)
                        catalogs[package] = state.candidate
                        if requestedTools.contains(package) {
                            // CLI names carry no authority to select artifacts. Pin both
                            // digests from the helper's state before the combined review.
                            guard let installed = state.installed else { throw InstallError.message("\(package.name) is not installed.") }
                            if !state.updateAvailable {
                                if let error = state.discoveryError { throw InstallError.message(error) }
                                completed.insert(package.packageName)
                                unchanged.insert(package.packageName)
                                continue
                            }
                            replacements[package] = (state.candidate.digest, installed.digest)
                        }
                        if let upgrade = replacements[package] {
                            guard state.candidate.digest == upgrade.candidate, state.installed?.digest == upgrade.replacing, state.updateAvailable else { throw InstallError.message("\(package.name) changed. Refresh before upgrading.") }
                            candidates.append(package)
                        } else if state.installed == nil { candidates.append(package) }
                        else { completed.insert(package.packageName); unchanged.insert(package.packageName) }
                    } catch InstallError.canceled { throw InstallError.canceled }
                    catch is CancellationError { throw CancellationError() }
                    catch where batch {
                        failures.append("Skipped \(package.name) — \(error.localizedDescription)")
                    }
                }
                let revision = approvals.currentRevision
                approvalRevision = revision
                var manualReview = false
                var reviewed = false
                var downloads: [ManagedPackage: Task<Void, Never>] = [:]
                defer { for download in downloads.values { download.cancel() } }
                var ticket: ToolApprovals.ReviewWindow?
                var matchedWindow: UUID?
                var batchApproval: BatchApproval?
                var commandLinks: [String: Set<String>] = [:]
                if installing && batch, bottles.contains(where: { SandboxedFormula.qualifiedName(for: $0) != nil }) {
                    for prefix in ["/opt/homebrew", "/usr/local"] {
                        commandLinks.merge(HomebrewMigration.linkedCommands(in: prefix)) { $0.union($1) }
                    }
                }
                var retrying = false
                @MainActor func attempt(_ bottles: [String]) async throws {
                    guard connected.withLock({ $0 }), approvals.isAvailable, revision == approvals.currentRevision,
                          !operation.canceled else { throw InstallError.canceled }
                    var pendingTools = reviewed ? [] : candidates
                    let subjects = bottles + pendingTools.map(\.name)
                    if retrying { operation.retryPackages(subjects, upgrading: upgrading) }
                    retrying = true
                    let review = bottles.isEmpty && !cleaning ? nil : try await client.prepare(packageRequest ?? bottles.joined(separator: "\n"), upgrading: upgrading, removing: removing, cleaning: cleaning, batch: batch,
                        skipRunning: upgrading && cliPackageRequest && !allowRunning)
                    if !reviewed, installing, !cleaning, let review {
                        for tool in managedDependencies(review.packages.map(\.name)) where !managed.contains(tool) {
                            let state = try await installation.state(tool: tool.rawValue)
                            if state.installed == nil {
                                catalogs[tool] = state.candidate
                                candidates.append(tool)
                            }
                        }
                        pendingTools = candidates
                    }
                    if !reviewed, review?.packages.contains(where: { $0.name == "cf" }) == true,
                       let index = candidates.firstIndex(where: { $0.packageName == "cloudflare-cli" }) {
                        candidates.remove(at: index)
                        pendingTools = candidates
                        failures.append("Skipped cloudflare-cli — conflicts with cf.")
                    }
                    guard connected.withLock({ $0 }) else { throw InstallError.message("Installation requester disconnected.") }
                    guard !operation.canceled else { throw InstallError.canceled }
                    if review?.current != false && pendingTools.isEmpty {
                        completed.formUnion(bottles)
                        if batch { unchanged.formUnion(bottles); return }
                        let subject = bottles.isEmpty ? name : bottles.joined(separator: ", ")
                        if cleaning { results.append("No inactive versions are eligible for cleanup.") }
                        else if removing { results.append("Already uninstalled.") }
                        else if upgrading { results.append("\(subject) and its dependencies are already current.") }
                        else { results.append("Already installed: \(review?.goPackagePath ?? review?.cargoCrateName ?? subject).") }
                        return
                    }
                    func checkRunning(_ review: BottleReview?) throws {
                        if cliPackageRequest, !allowRunning, let running = review?.running, !running.isEmpty {
                            throw InstallError.message("Running packages: " + running.joined(separator: ", ") + ". Retry with bru upgrade --allow-running.")
                        }
                    }
                    try checkRunning(review)
                    let pending = review?.current == false ? review : nil
                    if batch {
                        let requested = Set(pending?.requested.components(separatedBy: "\n") ?? [])
                        unchanged.formUnion(bottles.filter { !requested.contains($0) })
                    }
                    if removing, !cleaning, !names.contains(where: { $0.hasPrefix("npm.") || $0.hasPrefix("go.") || $0.hasPrefix("cargo.") || $0.hasPrefix("rustup.") }), let requester, let pending, pending.removing == true, let digest = pending.removalPlanDigest {
                        try await requester.revalidate()
                        ticket = try approvals.reviewWindow(evidence: requester.evidence, action: "Uninstall", subject: pending.requested,
                            revision: nil, binding: [digest])
                    }
                    matchedWindow = approvals.matchingReview(ticket)
                    let proposal = installing && batch ? pending.map { BatchApproval($0, links: commandLinks) } : nil
                    let retryApproved = proposal.map { batchApproval?.coversRetry($0) == true } == true
                    let automatic = try await automaticPackageApproval(requester)
                    guard packageRevision == approvals.packagePolicyRevision else { throw InstallError.canceled }
                    if automatic || matchedWindow != nil || retryApproved {
                        operation.beginApprovedOperation()
                    } else {
                        manualReview = true
                        caller.begin(operation.window.title)
                        let requested = Set(bottles + pendingTools.map(\.packageName))
                        try await operation.review(pending, managed: pendingTools, catalogs: catalogs, requested: requested,
                                                   windowSummary: ticket?.summary, proposedCommands: proposal?.commands ?? [:],
                                                   authentication: approvals, willPresent: packageApprovalNotice)
                        batchApproval = operation.selectedHooks.isEmpty ? proposal : nil
                    }
                    if ticket != nil { try await requester?.revalidate() }
                    guard connected.withLock({ $0 }), approvals.isAvailable, revision == approvals.currentRevision else {
                        throw InstallError.message("Approval settings changed or requester disconnected.")
                    }
                    try caller.accept()
                    reviewed = true
                    // Only warm the existing verified download cache after combined approval.
                    // Publication still checks the reviewed catalog and retries a failed fetch.
                    if batch && (pending != nil || pendingTools.count > 1) {
                        for tool in pendingTools {
                            guard let catalog = catalogs[tool], let artifact = ToolArtifact(package: tool) else { continue }
                            downloads[tool] = Task {
                                guard !Task.isCancelled, (try? tool.validate(catalog)) != nil else { return }
                                _ = try? await ToolDownload.shared.fetch(artifact, reviewed: catalog)
                            }
                        }
                    }
                    var skipped: [String: String] = [:]
                    func recordPartial(_ outcome: PartialInstallation) {
                        completed.formUnion(outcome.succeeded)
                        if !outcome.succeeded.isEmpty {
                            results.append((outcome.upgrading ? "Upgraded " : "Installed ") + outcome.succeeded.joined(separator: ", ") + ".")
                        }
                        failures += outcome.failures
                        failures += skipped.keys.sorted().map { "Skipped \($0) — \(skipped[$0]!)" }
                    }
                    if let pending {
                        if pending.resolved == true { packagePreparationNotice() }
                        var next = try await client.approve(pending, hooks: operation.selectedHooks)
                        var additionalDownload = false
                        while case .reviewDownload(let download) = next {
                            additionalDownload = true
                            guard download.job == pending.job, download.requested == pending.requested, download.downloadSize != nil else {
                                throw InstallError.message("Unexpected download approval.")
                            }
                            manualReview = true
                            caller.begin(download.downloadSize?.inputs == nil ? "Approve larger download" : "Review additional downloads")
                            try await operation.review(download, followUp: true, authentication: approvals) { [packageProgress] in
                                packageProgress("Waiting for approval of additional downloads in the installation window…")
                            }
                            guard connected.withLock({ $0 }), approvals.isAvailable, revision == approvals.currentRevision else {
                                throw InstallError.message("Approval settings changed or requester disconnected.")
                            }
                            try caller.accept()
                            next = try await client.approve(download)
                        }
                        switch next {
                        case .reviewDownload: throw InstallError.message("Unexpected download approval.")
                        case .partial(let outcome): recordPartial(outcome); return
                        case .current(let failures):
                            skipped = failures
                            let request = try BottlePlan.survivingRequest(pending.requested, skipped: skipped, batch: batch)
                            let current = request.components(separatedBy: "\n")
                            unchanged.formUnion(current)
                            results.append(current.joined(separator: ", ") + " and its dependencies are already current.")
                        case .completed(let result): results.append(result)
                        case .reviewCommands(let prepared):
                            skipped = prepared.skippedPackages ?? [:]
                            let survivors = try BottlePlan.survivingRequest(pending.requested, skipped: skipped, batch: batch)
                            guard pending.resolved == true, prepared.upgrading == pending.upgrading, prepared.job == pending.job, prepared.requested == survivors,
                                  prepared.resolved != true else { throw InstallError.message("Unexpected review of prepared packages.") }
                            try checkRunning(prepared)
                            if automatic && !additionalDownload {
                                try await requester?.revalidate()
                                guard packageRevision == approvals.packagePolicyRevision else { throw InstallError.canceled }
                            } else if additionalDownload || proposal?.coversPublication(prepared) != true {
                                manualReview = true
                                caller.begin(prepared.running != nil ? "Upgrade Running Packages" : prepared.upgrading ? "Upgrade Prepared Packages" : "Install Prepared Packages")
                                try await operation.review(prepared, followUp: true, authentication: approvals) { [packageProgress] in
                                    packageProgress("Waiting for approval of the prepared packages and their commands in the installation window…")
                                }
                            }
                            guard connected.withLock({ $0 }), approvals.isAvailable, revision == approvals.currentRevision else {
                                throw InstallError.message("Approval settings changed or requester disconnected.")
                            }
                            try caller.accept()
                            let final = try await client.approve(prepared)
                            if case .partial(let outcome) = final { recordPartial(outcome); return }
                            guard case .completed(let result) = final else {
                                throw InstallError.message("Unexpected additional review of prepared packages.")
                            }
                            results.append(result)
                        }
                    }
                    completed.formUnion(bottles.filter { skipped[$0] == nil })
                    failures += skipped.keys.sorted().map { "Skipped \($0) — \(skipped[$0]!)" }
                }
                if !bottles.isEmpty || !candidates.isEmpty || failures.isEmpty {
                    let batchFailures = try await runPackageBatch(bottles, batch: batch, attempt: attempt)
                    failures += batchFailures
                }
                // Resolution may have failed for every bottle before the combined review.
                if !reviewed && !candidates.isEmpty { try await attempt([]) }

                for package in candidates {
                    if let download = downloads.removeValue(forKey: package) {
                        operation.progress("Waiting for \(package.name) download…")
                        await download.value
                    }
                    guard !operation.canceled else { throw InstallError.canceled }
                    if !manualReview { try await requester?.revalidate() }
                    guard packageRevision == approvals.packagePolicyRevision else { throw InstallError.canceled }
                    guard connected.withLock({ $0 }), approvals.isAvailable, revision == approvals.currentRevision else {
                        throw InstallError.message("Approval settings changed or requester disconnected.")
                    }
                    do {
                        guard let candidate = catalogs[package] else { throw InstallError.message("Missing reviewed release.") }
                        try package.validate(candidate)
                        if let replacing = replacements[package]?.replacing {
                            operation.progress("Upgrading \(package.name)…")
                            let result = try await updates.update(candidate: candidate.digest, replacing: replacing, tool: package.rawValue, allowRunning: cliPackageRequest ? allowRunning : nil, foreground: false, requester: requester?.evidence) { message in
                                Task { @MainActor in operation.progress(message) }
                            }
                            results.append(result)
                        } else {
                            results.append(try await publishManagedPackage(package, reviewed: candidate, window: operation))
                        }
                        completed.insert(package.packageName)
                    } catch InstallError.canceled { throw InstallError.canceled }
                    catch is CancellationError { throw CancellationError() }
                    catch where batch {
                        failures.append("Skipped \(package.name) — \(error.localizedDescription)")
                    }
                }
                let report = PackageBatchResult(upgrading: upgrading, completed: completed, unchanged: unchanged, failures: failures)
                if !failures.isEmpty {
                    operation.showResult(report)
                    if migration {
                        let installed = items.filter { completed.contains(ManagedPackage(installName: $0)?.packageName ?? $0) }
                        reply(installed.isEmpty ? nil : installed.joined(separator: "\n"), failures.joined(separator: "\n"))
                    } else {
                        // The Packages toast only needs the totals. CLI callers need the full report.
                        reply(nil, showProgressWindow ? report.summary : report.summary + "\n" + report.details)
                    }
                    return
                }
                let result = batch && (showProgressWindow || upgrading) ? report.summary : results.joined(separator: "\n")
                operation.complete()
                if let matchedWindow { approvals.renewReview(matchedWindow) }
                else if operation.rememberApproval { approvals.openReview(ticket) }
                if reviewed { ApprovalCounts.shared.record(manualReview ? .manualApproval : .automaticApproval) }
                reply(migration ? name : result, nil)
            } catch {
                if operation.canceled { reply(nil, InstallError.canceled.localizedDescription) }
                else {
                    let message = ([error.localizedDescription] + results).joined(separator: "\n")
                    operation.fail(message)
                    if migration, !completed.isEmpty {
                        let installed = items.filter { completed.contains(ManagedPackage(installName: $0)?.packageName ?? $0) }
                        reply(installed.joined(separator: "\n"), error.localizedDescription)
                    } else {
                        reply(nil, message)
                    }
                }
            }
        }
    }
    private func publishManagedPackage(_ package: ManagedPackage, reviewed: Catalog, foreground: Bool = false, window: PackageOperationWindow? = nil) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            installation.perform(package == .gh ? "install" : package.rawValue + "-install", reviewed: reviewed, foreground: foreground, progress: { [packageProgress] message in
                packageProgress(message)
                if let window { Task { @MainActor in window.progress(message) } }
            }) { result, failure in
                if let result { continuation.resume(returning: result) }
                else { continuation.resume(throwing: InstallError.message(failure ?? "Package installation failed.")) }
            }
        }
    }
    private func installLatest(_ package: ManagedPackage, reply: @escaping @Sendable (String?, String?) -> Void) {
        Task {
            do {
                let state = try await installation.state(tool: package.rawValue)
                installPackage(package.rawValue, candidate: state.candidate.digest, reply: reply)
            } catch { reply(nil, error.localizedDescription) }
        }
    }
    func installPackage(_ name: String, candidate: String, reply: @escaping @Sendable (String?, String?) -> Void) {
        guard let package = ManagedPackage(rawValue: name), package.candidate != nil, Catalog.validDigest(candidate) else {
            reply(nil, "Unsupported package or changed candidate."); return
        }
        guard installingPackage.withLock({ busy in if busy { return false }; busy = true; return true }) else {
            reply(nil, "Package installation is already in progress."); return
        }
        let requesterProcess = try? scriptRequester()
        Task { @MainActor in
            defer { installingPackage.withLock { $0 = false }; PackageSnapshotCache.shared.changed() }
            do {
                guard approvals.isAvailable, connected.withLock({ $0 }) else { throw InstallError.message("Installation requester disconnected or approval service unavailable.") }
                let state = try await installation.state(tool: package.rawValue)
                guard state.installed == nil else { throw InstallError.message("Package is already installed. Use its supported update controls.") }
                guard state.candidate.digest == candidate else { throw InstallError.message("Update the installer; its candidate changed.") }
                let revision = approvals.currentRevision
                let caller = callerReview()
                caller.begin("Install " + package.name)
                defer { caller.finish() }
                let requester = await Self.packageRequester(requesterProcess)
                try package.validate(state.candidate)
                let automatic = try await automaticPackageApproval(requester)
                if reviewPackageInstall && !automatic {
                    try await PackageReview.confirm(package, candidate: state.candidate, requester: requester?.evidence, authentication: approvals, willPresent: packageApprovalNotice) {
                        self.connected.withLock { $0 } && self.approvals.isAvailable && revision == self.approvals.currentRevision
                    }
                }
                guard connected.withLock({ $0 }) else { throw InstallError.message("Installation requester disconnected.") }
                if !reviewPackageInstall { try await approvals.authenticate() }
                guard connected.withLock({ $0 }), revision == approvals.currentRevision else { throw InstallError.message("Approval settings changed or requester disconnected.") }
                try caller.accept()
                let result = try await publishManagedPackage(package, reviewed: state.candidate, foreground: !reviewPackageInstall)
                ApprovalCounts.shared.record(automatic ? .automaticApproval : .manualApproval)
                reply(result, nil)
            } catch { reply(nil, error.localizedDescription) }
        }
    }
    func jqInstallationState(reply: @escaping @Sendable (Data?, String?) -> Void) {
        packageInstallationState("jq", reply: reply)
    }
    func installJQ(candidate: String, reply: @escaping @Sendable (String?, String?) -> Void) {
        installPackage("jq", candidate: candidate, reply: reply)
    }
    func refreshBundledCLI(reply: @escaping @Sendable (String?, String?) -> Void) { installation.perform("refresh-cli", reply: reply) }
    func ghStatus(reply: @escaping @Sendable (String?, String?) -> Void) { installation.perform("status", reply: reply) }
    func installGH(reply: @escaping @Sendable (String?, String?) -> Void) {
        installLatest(.gh, reply: reply)
    }
    func removeGH(reply: @escaping @Sendable (String?, String?) -> Void) { installation.perform("remove", reply: reply) }

    func confirmHelperQuit(reply: @escaping @Sendable (Bool) -> Void) {
        Task { @MainActor in reply((NSApp.delegate as? HelperDelegate)?.confirmQuit() ?? false) }
    }
    func snapshot(version: Int, reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task {
            do { reply(try await engine.snapshot(version: version), nil) }
            catch { reply(nil, "Unsupported engine protocol.") }
        }
    }
    func setLoginEnabled(_ enabled: Bool, version: Int, reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task {
            do { reply(try await engine.setLoginEnabled(enabled, version: version), nil) }
            catch { reply(nil, "Could not change login startup: \(error.localizedDescription)") }
        }
    }
}

// NSXPCConnection supports concurrent sends and invalidation. The registry itself
// is locked; this wrapper carries only that Foundation thread-safe reference.
struct Peer: @unchecked Sendable { let connection: NSXPCConnection }

final class Server: NSObject, NSXPCListenerDelegate, Sendable {
    let engine: Engine
    let gpg: GPGService
    let ssh: SSHService
    let cloudGates: [String: ToolApprovals]
    let flyApprovals: ToolApprovals
    let cfApprovals: ToolApprovals
    let gcloudApprovals: ToolApprovals
    let awsApprovals: ToolApprovals
    let approvals: ToolApprovals
    private let requestedTool = Mutex<(tool: String, requestID: String?)?>(nil)
    private let connections = Mutex<[ObjectIdentifier: Peer]>([:])
    let installation: InstallationClient
    let updates: ToolUpdates
    @MainActor init(engine: Engine, approvals: ToolApprovals, awsApprovals: ToolApprovals, gcloudApprovals: ToolApprovals, cfApprovals: ToolApprovals, flyApprovals: ToolApprovals, cloudGates: [String: ToolApprovals] = [:], ssh: SSHService, gpg: GPGService) { self.gpg = gpg; self.ssh = ssh; self.cloudGates = cloudGates; self.flyApprovals = flyApprovals; self.cfApprovals = cfApprovals; self.gcloudApprovals = gcloudApprovals; self.awsApprovals = awsApprovals; self.engine = engine; self.approvals = approvals; installation = InstallationClient(); updates = ToolUpdates(installer: installation) }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard connection.effectiveUserIdentifier == getuid() else { return false }
        connection.setCodeSigningRequirement(Identity.requirement(for: Identity.app))
        connection.exportedInterface = NSXPCInterface(with: EngineService.self)
        let peer = Peer(connection: connection)
        let report: @Sendable (String) -> Void = { message in
            (peer.connection.remoteObjectProxyWithErrorHandler { _ in } as? AppEvents)?.packageInstallationProgress?(message)
        }
        let session = Session(engine: engine, installation: installation, approvals: approvals, awsApprovals: awsApprovals, gcloudApprovals: gcloudApprovals, cfApprovals: cfApprovals, flyApprovals: flyApprovals, cloudGates: cloudGates, updates: updates, ssh: ssh, gpg: gpg, reviewPackageInstall: true,
                              packageApprovalNotice: { report("Waiting for approval in the separate installation window…") },
                              packagePreparationNotice: { report("Preparing approved packages…") }, packageProgress: report)
        connection.exportedObject = session
        connection.remoteObjectInterface = NSXPCInterface(with: AppEvents.self)
        let key = ObjectIdentifier(connection)
        connection.interruptionHandler = { session.connected.withLock { $0 = false }; peer.connection.invalidate() }
        connection.invalidationHandler = { [weak self] in
            session.connected.withLock { $0 = false }
            self?.connections.withLock { _ = $0.removeValue(forKey: key) }
        }
        connections.withLock { $0[key] = Peer(connection: connection) }
        connection.activate()
        if let target = requestedTool.withLock({ value in let tool = value; value = nil; return tool }) {
            (connection.remoteObjectProxyWithErrorHandler { _ in } as? AppEvents)?.showTool(target.tool, requestID: target.requestID)
        }
        return true
    }

    func showTool(_ tool: String, requestID: String? = nil) {
        requestedTool.withLock { $0 = (tool, requestID) }
        let peers = connections.withLock { Array($0.values) }
        for peer in peers { (peer.connection.remoteObjectProxyWithErrorHandler { _ in } as? AppEvents)?.showTool(tool, requestID: requestID) }
        if !peers.isEmpty { requestedTool.withLock { $0 = nil } }
    }

    func notifyQuit(completion: @escaping @Sendable () -> Void) {
        let peers = connections.withLock { Array($0.values) }
        let group = DispatchGroup()
        for peer in peers {
            group.enter()
            let finished = Mutex(false)
            let finish: @Sendable () -> Void = {
                let first = finished.withLock { value in
                    guard !value else { return false }
                    value = true
                    return true
                }
                if first { group.leave() }
            }
            guard let proxy = peer.connection.remoteObjectProxyWithErrorHandler({ _ in finish() }) as? AppEvents else {
                finish()
                continue
            }
            proxy.helperWillQuit(reply: finish)
        }
        group.notify(queue: .main, execute: completion)
    }
}
