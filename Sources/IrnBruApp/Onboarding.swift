import AppKit
import IrnBruCore
import IrnBruAuthorization
import IrnBruInstallation
import ServiceManagement
import LocalAuthentication

struct OnboardingProgress {
    enum Step: String, CaseIterable {
        case welcome, keychain, homebrew, tools, finish
        var title: String {
            switch self {
            case .welcome: "Homebrew, rebuilt for agents"
            case .keychain: "Customize IrnBru"
            case .homebrew: "Migrate from Homebrew"
            case .tools: "Remove Exposed Credentials"
            case .finish: "Onboarding Complete"
            }
        }
    }
    let defaults: UserDefaults
    var shouldPresent: Bool { !defaults.bool(forKey: "onboardingDismissed") }
    var step: Step {
        get {
            let stored = defaults.string(forKey: "onboardingStep") ?? ""
            return stored == "ecosystems" ? .keychain : Step(rawValue: stored) ?? .welcome
        }
        nonmutating set { defaults.set(newValue.rawValue, forKey: "onboardingStep") }
    }
    func dismiss() { defaults.set(true, forKey: "onboardingDismissed") }
    static func steps(hasTools: Bool) -> [Step] { Step.allCases.filter { hasTools || $0 != .tools } }
}

struct OnboardingDiscovery {
    let tools: [String]
    let formulae: [String]
    let notes: [String]
    var indirectDependencies = Set<String>()
    var indirectDependencyCount: Int { indirectDependencies.count }
    var credentialPackages: [String] = []
    var caskOnlyPackages = Set<String>()
    var homebrewInode: UInt64?
    var intelHomebrewInode: UInt64?
    var brewPrefixes: [String: UInt64] {
        ["/opt/homebrew": homebrewInode, "/usr/local": intelHomebrewInode].compactMapValues { $0 }
    }
    var hasAutomicVaultTap = false

    var canTrashPrefix: Bool { !hasAutomicVaultTap && notes.isEmpty }

    private static func isAutomicVault(_ receipt: [String: Any]) -> Bool {
        let tap = (receipt["source"] as? [String: Any])?["tap"] as? String
        return tap?.lowercased().hasPrefix("automic-vault/") == true
    }

    // The installer resolves owner/tap on GitHub. A local tap can use the same
    // label for a different repository, so check its origin before offering it.
    private static func hasGitHubOrigin(_ tap: String, prefix: String) -> Bool {
        let repo = tap.replacingOccurrences(of: "/", with: "/homebrew-")
        let path = prefix + "/Library/Taps/" + repo + "/.git/config"
        guard let config = try? String(contentsOfFile: path, encoding: .utf8) else { return false }
        var origin = false
        var urls: [String] = []
        for raw in config.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") { origin = line == #"[remote "origin"]"# }
            guard origin else { continue }
            let pair = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            if pair.count == 2, pair[0] == "url" { urls.append(pair[1]) }
        }
        return urls.count == 1 && ["https://github.com/", "git@github.com:", "ssh://git@github.com/"].contains {
            urls[0] == $0 + repo || urls[0] == $0 + repo + ".git"
        }
    }

    func migratedRacks(in installed: Set<String>) -> Set<String> {
        // Match the full source before reducing to a Cellar directory name.
        let matches = Set(formulae + credentialPackages).subtracting(caskOnlyPackages).intersection(installed)
        return Set(matches.map { ($0 as NSString).lastPathComponent })
    }

    static func scan(prefixes: [String] = ["/opt/homebrew", "/usr/local"],
                     paths: [String] = (ProcessInfo.processInfo.environment["PATH"] ?? "").components(separatedBy: ":") + ["/opt/homebrew/bin", "/usr/local/bin", "/opt/bru/bin"]) -> Self {
        let fm = FileManager.default
        let tools = CredentialTool.allCases.filter { tool in
            guard tool.packageName != nil else { return false }
            let names = tool == .cf ? ["cloudflare"] : tool == .fly ? ["flyctl"]
                : tool == .vercel ? ["vercel", "vc"] : [tool.rawValue]
            return paths.filter { $0.hasPrefix("/") }.contains { path in
                (path == "/opt/bru/bin" && fm.isExecutableFile(atPath: path + "/" + tool.rawValue)) ||
                names.contains { fm.isExecutableFile(atPath: path + "/" + $0) }
            }
        }.map(\.rawValue)
        var formulae = Set<String>(), dependencies = Set<String>(), explicit = Set<String>(), notes: [String] = []
        var credentialPackages = Set<String>(), managedCasks = Set<String>()
        var hasAutomicVaultTap = false
        func brewInode(_ prefix: String) -> UInt64? {
            var info = stat()
            guard prefixes.contains(prefix), lstat(prefix, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                  fm.isExecutableFile(atPath: prefix + "/bin/brew") else { return nil }
            return info.st_ino
        }
        for prefix in prefixes {
            // Leave AV to its users, including a tapped repository with no installed packages.
            if fm.fileExists(atPath: prefix + "/Library/Taps/automic-vault/homebrew-isotopes") {
                hasAutomicVaultTap = true
            }
            // Only this cask has a reviewed managed replacement.
            let caskroom = prefix + "/Caskroom"
            var casks: [String] = []
            if fm.fileExists(atPath: caskroom) {
                do { casks = try fm.contentsOfDirectory(atPath: caskroom).sorted() }
                catch { notes.append("Could not read \(caskroom): \(error.localizedDescription)") }
            }
            for token in casks where token != ".DS_Store" {
                let receipt = URL(fileURLWithPath: prefix).appendingPathComponent("Caskroom/\(token)/.metadata/INSTALL_RECEIPT.json")
                let fields = (try? Data(contentsOf: receipt)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                if let fields, isAutomicVault(fields) {
                    hasAutomicVaultTap = true
                    continue
                }
                if ["gcloud-cli", "google-cloud-sdk"].contains(token),
                   (fields?["source"] as? [String: Any])?["tap"] as? String == "homebrew/cask" {
                    managedCasks.insert(ManagedPackage.gcloud.packageName)
                } else {
                    let artifacts = fields?["uninstall_artifacts"] as? [[String: Any]] ?? []
                    let pkg = artifacts.contains { artifact in
                        (artifact["uninstall"] as? [[String: Any]])?.contains { $0["pkgutil"] != nil } == true
                    }
                    notes.append("\(token) — unsupported " + (pkg ? ".pkg cask" : "cask"))
                }
            }
            let cellar = URL(fileURLWithPath: prefix).appendingPathComponent("Cellar")
            guard fm.fileExists(atPath: cellar.path) else { continue }
            do {
                for name in try fm.contentsOfDirectory(atPath: cellar.path).sorted() {
                    if name == ".DS_Store" { continue }
                    guard BottlePlan.validName(name) else {
                        notes.append("\(name): unrecognized package; review manually.")
                        continue
                    }
                    let directory = cellar.appendingPathComponent(name)
                    let versions = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                    let receipts = versions.compactMap { version -> [String: Any]? in
                        guard let data = try? Data(contentsOf: version.appendingPathComponent("INSTALL_RECEIPT.json")) else { return nil }
                        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                    }
                    // Cleanup moves whole racks, so retain every version if any belongs to AV.
                    if receipts.contains(where: isAutomicVault) {
                        hasAutomicVaultTap = true
                        continue
                    }
                    if receipts.count != versions.count {
                        notes.append("\(name): unreadable installation receipt; review manually.")
                    }
                    let requested = receipts.filter { $0["installed_on_request"] as? Bool == true }
                    if !requested.isEmpty {
                        explicit.insert(name)
                        guard receipts.count == versions.count else { continue }
                        let taps = receipts.compactMap { ($0["source"] as? [String: Any])?["tap"] as? String }
                        guard let tap = taps.first, taps.count == receipts.count, taps.allSatisfy({ $0 == tap }) else {
                            notes.append("\(name): missing or conflicting tap information; review manually.")
                            continue
                        }
                        let qualified = tap + "/" + name
                        if tap == "homebrew/core", !name.hasPrefix("formula.") {
                            if let package = ManagedPackage(installName: name), package != .jq { credentialPackages.insert(name) }
                            else { formulae.insert(name) }
                        } else if tap != "homebrew/core", SandboxedFormula.storeName(for: qualified) != nil {
                            if hasGitHubOrigin(tap, prefix: prefix) { formulae.insert(qualified) }
                            else { notes.append("\(qualified): could not verify the GitHub tap origin; migrate manually.") }
                        } else { notes.append("\(name): unsupported formula or tap name; migrate manually.") }
                    } else if !receipts.isEmpty && receipts.count == versions.count && receipts.allSatisfy({
                        $0["installed_on_request"] as? Bool == false || $0["installed_as_dependency"] as? Bool == true
                    }) {
                        dependencies.insert(name)
                    } else { notes.append("\(name): installation reason unavailable; review manually.") }
                }
            } catch { notes.append("Could not read \(cellar.path): \(error.localizedDescription)") }
        }
        return Self(tools: tools, formulae: formulae.sorted(), notes: notes, indirectDependencies: dependencies.subtracting(explicit), credentialPackages: credentialPackages.union(managedCasks).sorted(),
                    caskOnlyPackages: managedCasks.subtracting(credentialPackages),
                    homebrewInode: brewInode("/opt/homebrew"), intelHomebrewInode: brewInode("/usr/local"), hasAutomicVaultTap: hasAutomicVaultTap)
    }
}

@MainActor final class SetupStatusField: NSTextField {
    var usesAlerts = false

    func reportError(_ message: String) {
        guard usesAlerts else { stringValue = message; return }
        stringValue = ""
        guard let window else { return }
        Onboarding.showError(message, in: window)
    }
}

@MainActor final class Onboarding: NSObject {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
    private let progress: OnboardingProgress
    private let discovery: OnboardingDiscovery
    private let peer: () -> EngineService?
    typealias InstallReply = @Sendable (String?, String?) -> Void
    private let install: (String, @escaping InstallReply) -> Void
    private let enableHelper: () -> Void
    private let finished: () -> Void
    private let content = NSStackView()
    private let heading = NSTextField(wrappingLabelWithString: "")
    private let scroll = NSScrollView()
    private var accountTools: [String] {
        Array(Set(discovery.tools).union(installedDuringSetup)).sorted()
    }
    private var installedDuringSetup = Set<String>()
    private var remainingPackages: [String] {
        discovery.credentialPackages.filter { !migratedPackages.contains($0) }
    }
    private weak var pickerAction: NSButton?
    private var deleting: CredentialTool?
    private var cleanupTargets: [CredentialTool: [CredentialCleanup]] = [:]
    private var scanRevision = UUID()
    private let scanCredentials: @Sendable (Set<CredentialTool>) -> [CredentialCleanup]
    private let counter = NSTextField(labelWithString: "")
    private let back = NSButton(image: NSImage(systemSymbolName: "chevron.backward", accessibilityDescription: "Back")!, target: nil, action: nil)
    private let next = NSButton(title: "Continue", target: nil, action: nil)
    private let standardClose = NSWindow.standardWindowButton(.closeButton, for: [.titled, .closable])
    private lazy var closeButton = standardClose ?? NSButton(title: "Close", target: nil, action: nil)
    private var helperRegistrationStatus = SMAppService.daemon(plistName: "dev.mxcl.irnbru.bru-installer.plist").status
    private var helperEnabled = false
    private var helperChecking = false
    private var helperBusy = false
    private let helperStatus = NSTextField(wrappingLabelWithString: "Connecting to the menu helper…")
    private let configure = NSButton(title: "Configure…", target: nil, action: nil)
    private var touchIDAvailable = false
    private var settingsBusy = false
    private var settingsRequest = UUID()
    let migrationProgress = MigrationProgressView()
    private let selectPackages = NSButton(title: "", target: nil, action: nil)
    private let packageInfo = NSButton(image: NSImage(systemSymbolName: "info.circle", accessibilityDescription: "Manual migration details")!, target: nil, action: nil)
    private let packagePopover = NSPopover()
    private var packageCheckboxes: [NSButton] = []
    private let uninstallHomebrew: ([String: UInt64], Set<String>) async -> HomebrewCleanup.Report
    private var uninstallRequested = true
    private var uninstallFailed = false
    private let trashHomebrew: (UInt64, [String]) async throws -> Bool
    private var migrationFailures: [String: String] = [:]
    private var cleanupNotes: [String] = []
    private var chosePackages = false
    private var migratedPackages = Set<String>()
    private var cleanupApproved = Set<String>()
    private var homebrewTrashed = false
    private var trashRequested = true
    private weak var trashCheckbox: NSButton?
    private var migrating = false
    private var migrationID = UUID()
    private var steps: [OnboardingProgress.Step] { OnboardingProgress.steps(hasTools: !accountTools.isEmpty) }
    init(peer: @escaping () -> EngineService?, install: @escaping (String, @escaping InstallReply) -> Void, enableHelper: @escaping () -> Void,
         defaults: UserDefaults = .standard, discovery: OnboardingDiscovery = .scan(),
         scanCredentials: @escaping @Sendable (Set<CredentialTool>) -> [CredentialCleanup] = CredentialCleanup.scan,
         uninstallHomebrew: @escaping ([String: UInt64], Set<String>) async -> HomebrewCleanup.Report = HomebrewCleanup.uninstall,
         trashHomebrew: @escaping (UInt64, [String]) async throws -> Bool = Onboarding.moveHomebrewToTrash, finished: @escaping () -> Void) {
        self.peer = peer; self.install = install; self.enableHelper = enableHelper; self.finished = finished
        self.scanCredentials = scanCredentials
        self.trashHomebrew = trashHomebrew
        self.uninstallHomebrew = uninstallHomebrew
        progress = OnboardingProgress(defaults: defaults); self.discovery = discovery
        super.init()
        window.title = "IrnBru Onboarding"; window.isReleasedWhenClosed = false
        window.autorecalculatesKeyViewLoop = true
        let root = NSView(); window.contentView = root
        scroll.verticalScrollElasticity = .none
        scroll.horizontalScrollElasticity = .none
        scroll.hasVerticalScroller = true; scroll.drawsBackground = false
        content.orientation = .vertical; content.alignment = .leading; content.spacing = 14
        let document = OnboardingDocument()
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        document.addSubview(content)
        counter.setContentHuggingPriority(.required, for: .horizontal)
        counter.setContentCompressionResistancePriority(.required, for: .horizontal)
        heading.font = .systemFont(ofSize: 24, weight: .semibold)
        counter.font = .systemFont(ofSize: 12, weight: .medium); counter.textColor = .secondaryLabelColor
        back.toolTip = "Back"; back.setAccessibilityLabel("Back")
        standardClose?.controlSize = .small
        closeButton.toolTip = "Close setup"; closeButton.setAccessibilityLabel("Close setup")
        back.target = self; back.action = #selector(goBack)
        next.target = self; next.action = #selector(goNext); next.keyEquivalent = "\r"
        closeButton.target = self; closeButton.action = #selector(dismissSetup)
        configure.target = self; configure.action = #selector(configureSettings)
        selectPackages.target = self; selectPackages.action = #selector(togglePackageSelection)
        packageCheckboxes = discovery.formulae.map { name in
            let checkbox = NSButton(checkboxWithTitle: name, target: self, action: #selector(updateMigrationControls))
            checkbox.state = .on
            return checkbox
        }
        packageInfo.isBordered = false; packageInfo.controlSize = .small
        packageInfo.toolTip = "Manual migration details"
        packageInfo.setAccessibilityLabel("Manual migration details")
        packageInfo.target = self; packageInfo.action = #selector(showManualMigrationDetails)
        packagePopover.behavior = .transient
        let footer = NSStackView(views: [back, NSView(), configure, next]); footer.spacing = 12
        for view in [closeButton, counter, heading, scroll, footer] { view.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(view) }
        content.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            closeButton.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            standardClose == nil ? closeButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12) : closeButton.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            counter.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -28),
            counter.centerYAnchor.constraint(equalTo: heading.centerYAnchor),
            heading.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 28),
            heading.topAnchor.constraint(equalTo: closeButton.bottomAnchor, constant: 14),
            heading.trailingAnchor.constraint(equalTo: counter.leadingAnchor, constant: -12),
            scroll.leadingAnchor.constraint(equalTo: heading.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -28),
            scroll.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 18), scroll.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -32),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            content.leadingAnchor.constraint(equalTo: document.leadingAnchor), content.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            content.topAnchor.constraint(equalTo: document.topAnchor), content.bottomAnchor.constraint(equalTo: document.bottomAnchor),
            footer.leadingAnchor.constraint(equalTo: heading.leadingAnchor), footer.trailingAnchor.constraint(equalTo: scroll.trailingAnchor), footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -24)
        ])
        if !steps.contains(progress.step) { progress.step = .finish }
        render()
    }

    static func showError(_ message: String, in window: NSWindow) {
        let alert = NSAlert()
        alert.messageText = "Setup couldn’t complete this action"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.beginSheetModal(for: window)
    }
    func helperError(_ message: String) {
        updateHelperStatus("")
        Self.showError(message, in: window)
    }
    func disconnected(_ message: String) {
        settingsRequest = UUID(); settingsBusy = false
        updateMigrationControls()
        updateHelperStatus("Helper disconnected.")
        if migrating {
            migrationFailed("Connection lost. An approved installation may have completed. Check Packages before retrying.")
        } else {
            Self.showError(message, in: window)
        }
    }
    private func migrationFailed(_ message: String) {
        migrationID = UUID()
        migrating = false
        migrationProgress.stop()
        render()
        if message != InstallError.canceled.localizedDescription { Self.showError(message, in: window) }
    }
    func updateHelperStatus(_ message: String) {
        helperStatus.stringValue = message
        updateHelperControls(status: SMAppService.daemon(plistName: "dev.mxcl.irnbru.bru-installer.plist").status)
    }
    func setHelperChecking(_ checking: Bool) {
        helperChecking = checking
        updateMigrationControls()
    }
    func setHelperBusy(_ busy: Bool) {
        helperBusy = busy
        updateHelperControls(status: SMAppService.daemon(plistName: "dev.mxcl.irnbru.bru-installer.plist").status)
    }
    func updateHelperControls(status: SMAppService.Status, setupComplete: Bool = InstallerUpdate.setupComplete) {
        helperEnabled = status == .enabled && setupComplete
        helperRegistrationStatus = status
        helperStatus.isHidden = status != .requiresApproval && !helperBusy
        if status == .requiresApproval { helperStatus.stringValue = "Approve the helper in System Settings, then return to IrnBru." }
        else if helperBusy { helperStatus.stringValue = "Enabling helper…" }
        updateMigrationControls()
    }

    private func add(_ view: NSView) {
        content.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
    }
    private func note(_ text: String) {
        add(GlossaryLabel(text, color: .secondaryLabelColor))
    }
    private func render() {
        packagePopover.close()
        scanRevision = UUID()
        cleanupTargets.removeAll()
        for view in content.arrangedSubviews { content.removeArrangedSubview(view); view.removeFromSuperview() }
        let step = progress.step
        heading.stringValue = migrating && step == .homebrew ? "Migrating Packages" : step.title
        counter.stringValue = "ONBOARDING  ·  \((steps.firstIndex(of: step) ?? 0) + 1) OF \(steps.count)"
        updateMigrationControls()
        switch step {
        case .welcome:
            add(OnboardingArt(mural: true))
            note("IrnBru is Homebrew, rebuilt for agents. Protected installs, Installation Control & Granular Execution Control.")
            note("To get started we need to first enable the IrnBru Privileged Helper.")
            add(helperStatus)
            helperStatus.isHidden = !helperBusy && helperRegistrationStatus != .requiresApproval
        case .keychain:
            touchIDAvailable = LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
            var options = [
                (OnboardingSettingsView.rememberTitle, OnboardingSettingsView.rememberExplanation(.standard)),
                (OnboardingSettingsView.flashTitle, OnboardingSettingsView.flashExplanation),
                ("Sync with iCloud Keychain", "Save credentials and tokens once and use them on your other Macs."),
                ("Allow access while locked", "After the first unlock, tools can keep using saved credentials when you lock your Mac."),
                (OnboardingSettingsView.majorUpgradeTitle, OnboardingSettingsView.majorUpgradeExplanation)
            ]
            if touchIDAvailable { options.insert((OnboardingSettingsView.touchIDTitle, OnboardingSettingsView.touchIDExplanation), at: 0) }
            for (title, description) in options {
                let title = GlossaryLabel(title, font: .boldSystemFont(ofSize: NSFont.systemFontSize))
                add(title)
                content.setCustomSpacing(4, after: title)
                note(description)
            }
        case .homebrew:
            if migrating {
                add(migrationProgress)
                break
            }
            migrationChoice("Migrate all Homebrew packages", "Install selected packages with IrnBru. Choose whether to uninstall migrated formulae and move Homebrew to Trash.", "Choose Packages…", #selector(choosePackages), available: !packageCheckboxes.isEmpty || !remainingPackages.isEmpty)
            migrationChoice("Migrate hardened tools", "Use IrnBru’s credential and execution controls for selected tools. Keep using Homebrew for everything else.", "Choose Tools…", #selector(chooseCredentialTools), available: !remainingPackages.isEmpty)
            migrationChoice("Skip migration", "Keep your current setup. You can return here from the Help menu.", "Skip", #selector(skipMigration), available: true)
        case .tools:
            note("Other apps running as you can read these local credentials. Delete them only if you can sign in again. You can skip this step and return from Help → Set Up IrnBru.")
            addCleanupRows()
        case .finish:
            add(OnboardingArt())
            if chosePackages || (!discovery.notes.isEmpty && discovery.formulae.isEmpty && discovery.credentialPackages.isEmpty) {
                let remaining = Set(discovery.formulae + discovery.credentialPackages).subtracting(migratedPackages)
                let skipped = remaining.subtracting(migrationFailures.keys)
                let failed = remaining.sorted().compactMap { name in migrationFailures[name].map { name + " — " + $0 } }
                let issues = discovery.notes + failed
                if !issues.isEmpty || !skipped.isEmpty || !cleanupNotes.isEmpty || !migratedPackages.isEmpty {
                    add(GlossaryLabel("Homebrew migration report", font: .boldSystemFont(ofSize: NSFont.systemFontSize)))
                    if !migratedPackages.isEmpty { note("Installed\n" + migratedPackages.sorted().joined(separator: ", ")) }
                    if !issues.isEmpty { note("Couldn’t migrate\n" + issues.joined(separator: "\n")) }
                    if !skipped.isEmpty { note("Skipped by choice\n" + skipped.sorted().joined(separator: ", ")) }
                    for line in cleanupNotes { note(line) }
                }
            }
            note("Open a new Terminal window and run /opt/bru/bin/bru doctor to check helper setup and see where your tools resolve.")
            note("You’re ready to explore. Find packages in the sidebar, and adjust credential access and Keychain defaults in Settings.")
            let commands = installedDuringSetup.sorted().compactMap { ManagedPackage(rawValue: $0)?.command }
            if homebrewTrashed {
                note("Homebrew is in your Trash. You can find its configuration and data in the homebrew folder there.")
            } else if !commands.isEmpty {
                note("Run " + commands.joined(separator: " or ") + " to use IrnBru’s protected tools. Your usual brew commands still manage the rest.")
            } else {
                note("Put /opt/bru/bin before Homebrew in your PATH. Check migrated tools before removing originals or plaintext keys. Revisit setup from Help → Set Up IrnBru.")
            }
        }
        window.contentView?.layoutSubtreeIfNeeded()
        let chromeHeight = window.contentLayoutRect.height - scroll.frame.height
        let contentHeight = ceil(content.fittingSize.height)
        window.setContentSize(NSSize(width: 540, height: min(660, max(300, chromeHeight + contentHeight))))
        window.contentView?.layoutSubtreeIfNeeded()
        scroll.contentView.scroll(to: .zero)
        window.recalculateKeyViewLoop()
        if !next.isHidden { window.makeFirstResponder(next) }
    }
    private func migrationChoice(_ title: String, _ detail: String, _ action: String, _ selector: Selector, available: Bool) {
        let label = GlossaryLabel(title, font: .boldSystemFont(ofSize: NSFont.systemFontSize))
        let note = NSTextField(wrappingLabelWithString: detail)
        note.textColor = .secondaryLabelColor
        let text = NSStackView(views: [label, note])
        text.orientation = .vertical; text.alignment = .leading; text.spacing = 4
        let button = NSButton(title: action, target: self, action: selector)
        button.isEnabled = available
        button.widthAnchor.constraint(equalToConstant: 138).isActive = true
        let row = NSStackView(views: [text, button])
        row.spacing = 16
        note.widthAnchor.constraint(equalTo: text.widthAnchor).isActive = true
        add(row)
    }

    @objc private func skipMigration() {
        advance()
    }
    @objc private func choosePackages() { chooseMigration(credentialToolsOnly: false) }
    @objc private func chooseCredentialTools() { chooseMigration(credentialToolsOnly: true) }

    private func chooseMigration(credentialToolsOnly: Bool) {
        guard !migrating, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = credentialToolsOnly ? "Choose hardened tools to install" : "Choose packages to migrate"
        alert.informativeText = credentialToolsOnly
            ? "Select hardened tools to install. You can review exposed credentials on the next screen."
            : "Select packages to install immutably to `/opt/bru`. Google Cloud CLI is the only supported cask. You can review exposed credentials after installation."
        let tools = remainingPackages.map {
            let box = NSButton(checkboxWithTitle: $0, target: self, action: #selector(updateMigrationControls))
            box.state = .on
            return box
        }
        let boxes = credentialToolsOnly ? tools : packageCheckboxes + tools
        let originalSelection = boxes.map(\.state)
        let footer = NSStackView(views: [selectPackages, NSView()])
        selectPackages.controlSize = .small
        if !credentialToolsOnly {
            if discovery.indirectDependencyCount > 0 {
                let count = NSTextField(labelWithString: "About \(discovery.indirectDependencyCount) indirect dependencies with all packages")
                count.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
                count.textColor = .secondaryLabelColor
                footer.addArrangedSubview(count)
            }
            footer.addArrangedSubview(packageInfo)
        }
        let table = MigrationPackageTable(boxes: boxes, footer: footer)
        let uninstall = NSButton(checkboxWithTitle: "Uninstall migrated formulae with brew rm", target: nil, action: nil)
        if !credentialToolsOnly, !discovery.brewPrefixes.isEmpty, !homebrewTrashed {
            uninstall.state = uninstallRequested ? .on : .off
            table.addCleanupOption(uninstall, "Permanently remove each successfully migrated formula and its unused dependencies, even if other migrations fail. Packages still needed by Homebrew stay installed.")
        }
        if !credentialToolsOnly, discovery.homebrewInode != nil, !homebrewTrashed {
            let checkbox = NSButton(checkboxWithTitle: "Move /opt/homebrew to Trash", target: self, action: #selector(changeTrashPreference(_:)))
            trashCheckbox = checkbox
            table.addCleanupOption(checkbox, "Only after all packages migrate and any requested uninstalls succeed. If you keep Homebrew, some apps may use its tools instead of IrnBru’s. You’re responsible for putting /opt/bru/bin first in PATH and updating app settings.")
        }
        alert.accessoryView = table
        let action = alert.addButton(withTitle: credentialToolsOnly ? "Install Selected Tools" : "Migrate")
        alert.addButton(withTitle: "Cancel")
        pickerAction = action
        pickerBoxes = boxes
        updateMigrationControls()
        alert.beginSheetModal(for: window) { [weak self] result in
            guard let self else { return }
            let moveToTrash = self.trashCheckbox?.state == .on && self.trashCheckbox?.isEnabled == true
            self.trashCheckbox = nil
            self.pickerBoxes = []; self.pickerAction = nil
            guard result == .alertFirstButtonReturn else {
                for (box, state) in zip(boxes, originalSelection) { box.state = state }
                return
            }
            if !credentialToolsOnly { self.uninstallRequested = uninstall.state == .on }
            self.migratePackages(boxes.filter { $0.state == .on }.map(\.title), hardenedToolsOnly: credentialToolsOnly, moveToTrash: moveToTrash)
        }
    }
    private func addCleanupRows() {
        let tools = accountTools.compactMap(CredentialTool.init(rawValue:)).filter { $0.packageName != nil }
        var rows: [CredentialTool: (NSTextField, NSButton)] = [:]
        for tool in tools {
            let title = NSTextField(labelWithString: tool.title)
            title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
            let status = NSTextField(labelWithString: deleting == tool ? "Deleting…" : "Checking…")
            status.textColor = .secondaryLabelColor
            let labels = NSStackView(views: [title, status])
            labels.orientation = .vertical
            labels.alignment = .leading
            let button = NSButton(title: "Delete…", target: self, action: #selector(deleteCredentials(_:)))
            button.identifier = .init(tool.rawValue)
            button.setAccessibilityLabel("Delete exposed credentials for " + tool.title)
            button.isEnabled = false
            add(NSStackView(views: [labels, NSView(), button]))
            rows[tool] = (status, button)
        }
        guard deleting == nil else { return }
        let revision = scanRevision
        Task { [weak self, scanCredentials] in
            let results = await Task.detached(priority: .utility) { scanCredentials(Set(tools)) }.value
            guard let self, scanRevision == revision else { return }
            cleanupTargets = Dictionary(grouping: results, by: \.tool)
            for (tool, (status, button)) in rows {
                let targets = cleanupTargets[tool, default: []]
                status.stringValue = switch targets.count {
                case 0: "No exposed credentials found"
                case 1: "1 exposed location"
                default: "\(targets.count) exposed locations"
                }
                button.toolTip = targets.map(\.location).joined(separator: "\n")
                button.isEnabled = !targets.isEmpty
            }
        }
    }

    private static func cleanupConfirmation(_ tool: CredentialTool, locations: [String]) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete exposed credentials for \(tool.title)?"
        alert.informativeText = "This permanently removes local credentials for all accounts in the locations below. It won’t copy them into IrnBru or revoke them with the provider. You may need to sign in again."
        let list = NSTextView.scrollableTextView()
        list.frame.size = NSSize(width: 360, height: min(160, 24 + 18 * CGFloat(locations.count)))
        let text = list.documentView as? NSTextView
        text?.isEditable = false
        text?.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        text?.string = locations.joined(separator: "\n")
        alert.accessoryView = list
        let cancel = alert.addButton(withTitle: "Cancel")
        cancel.keyEquivalent = "\r"
        let remove = alert.addButton(withTitle: "Delete Credentials")
        remove.hasDestructiveAction = true
        return alert
    }

    @objc private func deleteCredentials(_ sender: NSButton) {
        guard deleting == nil, window.attachedSheet == nil,
              let name = sender.identifier?.rawValue, let tool = CredentialTool(rawValue: name),
              let targets = cleanupTargets[tool], !targets.isEmpty else { return }
        let alert = Self.cleanupConfirmation(tool, locations: targets.map(\.location))
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertSecondButtonReturn, let self else { return }
            deleting = tool
            render()
            Task {
                let failure = await Task.detached(priority: .userInitiated) { () -> String? in
                    do {
                        for target in targets { try target.delete() }
                        return nil
                    } catch { return error.localizedDescription }
                }.value
                deleting = nil
                render()
                if let failure { Self.showError(failure, in: window) }
            }
        }
    }

    private var pickerBoxes: [NSButton] = []
    static func helperConfirmation() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Enable the IrnBru helper?"
        alert.informativeText = "The helper runs in the background to handle credential approvals and install protected packages with administrator privileges. Setup also installs bru in /opt/bru/bin and adds that directory to PATH for new login shells. macOS may ask you to approve it in System Settings."
        alert.addButton(withTitle: "Enable Helper")
        alert.addButton(withTitle: "Cancel")
        let link = NSTextField(labelWithString: "")
        link.attributedStringValue = NSAttributedString(string: "Read more in the GitHub README", attributes: [
            .link: URL(string: "https://github.com/irnbru-pm/irnbru#readme")!,
            .foregroundColor: NSColor.linkColor
        ])
        link.isSelectable = true; link.allowsEditingTextAttributes = true
        link.sizeToFit()
        alert.accessoryView = link
        return alert
    }
    @objc private func goBack() {
        guard !migrating, let index = steps.firstIndex(of: progress.step), index > 0 else { return }
        progress.step = steps[index - 1]; render()
    }
    @objc private func goNext() {
        guard !migrating, !helperBusy, !settingsBusy, progress.step != .welcome || !helperChecking else { return }
        if progress.step == .keychain { chooseSettings(configuring: false); return }
        if progress.step == .welcome && !helperEnabled {
            guard window.attachedSheet == nil else { return }
            Self.helperConfirmation().beginSheetModal(for: window) { [weak self] response in
                guard response == .alertFirstButtonReturn, let self, !self.helperBusy, !self.helperChecking else { return }
                self.enableHelper()
            }
            return
        }
        if progress.step == .homebrew { skipMigration() } else { advance() }
    }
    private func advance() {
        guard !migrating, let index = steps.firstIndex(of: progress.step) else { return }
        if index == steps.count - 1 { dismissSetup() }
        else { progress.step = steps[index + 1]; render() }
    }
    @objc private func dismissSetup() {
        guard !migrating else { return }
        progress.dismiss(); window.sheetParent?.endSheet(window); finished()
    }
    @objc private func togglePackageSelection() {
        let state: NSControl.StateValue = pickerBoxes.allSatisfy { $0.state == .on } ? .off : .on
        for checkbox in pickerBoxes { checkbox.state = state }
        updateMigrationControls()
    }
    @objc private func changeTrashPreference(_ sender: NSButton) {
        trashRequested = sender.state == .on
    }

    @objc private func updateMigrationControls() {
        back.isEnabled = !migrating && progress.step != .welcome
        closeButton.isEnabled = !migrating
        next.isHidden = progress.step == .homebrew
        let selected = pickerBoxes.filter { $0.state == .on }.count
        trashCheckbox?.state = trashRequested ? .on : .off
        pickerAction?.isEnabled = selected > 0
        if let action = pickerAction, action.title.hasPrefix("Migrate") {
            action.title = selected == 1 ? "Migrate 1 Package" : "Migrate \(selected) Packages"
        }
        selectPackages.title = selected == pickerBoxes.count ? "Deselect All" : "Select All"
        let title: String
        switch progress.step {
        case .welcome:
            if helperBusy { title = "Enabling…" }
            else if helperChecking { title = "Checking…" }
            else { title = helperEnabled ? "Continue" : "Enable Helper" }
        case .keychain: title = settingsBusy ? "Saving…" : "Use IrnBru Defaults"
        case .homebrew where migrating: title = "Migrating…"
        case .finish: title = "Finish"
        default: title = "Continue"
        }
        if next.title != title { next.title = title }
        next.isEnabled = !migrating && !settingsBusy && !(progress.step == .welcome && (helperBusy || helperChecking))
        configure.isHidden = progress.step != .keychain
        configure.isEnabled = !settingsBusy
        if settingsBusy || deleting != nil { back.isEnabled = false; closeButton.isEnabled = false; next.isEnabled = false }
    }
    @objc private func configureSettings() { chooseSettings(configuring: true) }
    private func settingsFailed(_ message: String) {
        settingsBusy = false; updateMigrationControls()
        Self.showError(message, in: window)
    }
    private func chooseSettings(configuring: Bool) {
        guard !settingsBusy, window.attachedSheet == nil else { return }
        guard let peer = peer() else { settingsFailed("Reconnect to the helper to save your settings."); return }
        settingsBusy = true; settingsRequest = UUID(); updateMigrationControls()
        let id = settingsRequest
        peer.keychainDefaults { [weak self] data, revision, error in
            Task { @MainActor in
                guard let self, self.settingsRequest == id else { return }
                guard let revision, let data, data.count <= 4096, let current = try? JSONDecoder().decode(KeychainDefaults.self, from: data) else {
                    self.settingsFailed(error ?? "Could not load Keychain settings."); return
                }
                let approvalRevision = self.touchIDAvailable ? revision : nil
                if configuring {
                    self.settingsBusy = false; self.updateMigrationControls()
                    let choices = OnboardingSettingsView(current: current,
                        deferMajorUpgrades: MajorUpgradePolicy.enabled, touchIDAvailable: self.touchIDAvailable)
                    let alert = NSAlert()
                    alert.messageText = "Customize IrnBru"
                    alert.informativeText = "Choose how IrnBru handles approvals, stores credentials and manages packages."
                    alert.accessoryView = choices
                    alert.addButton(withTitle: "Save and Continue"); alert.addButton(withTitle: "Cancel")
                    alert.beginSheetModal(for: self.window) { [weak self] response in
                        guard let self, response == .alertFirstButtonReturn, self.settingsRequest == id else { return }
                        self.saveSettings(choices.configuration, requireTouchID: choices.touchID.state == .on, approvalRevision: approvalRevision,
                                          deferMajorUpgrades: choices.deferMajors.state == .on, flash: choices.flash.state == .on)
                    }
                } else {
                    self.saveSettings(KeychainDefaults(revision: current.revision), requireTouchID: self.touchIDAvailable,
                                      approvalRevision: approvalRevision, deferMajorUpgrades: true, flash: true)
                }
            }
        }
    }
    private func saveSettings(_ settings: KeychainDefaults, requireTouchID: Bool, approvalRevision: String?,
                              deferMajorUpgrades: Bool, flash: Bool) {
        guard let peer = peer(), let data = try? JSONEncoder().encode(settings) else {
            settingsFailed("Reconnect to the helper to save your settings."); return
        }
        settingsBusy = true; updateMigrationControls()
        let id = settingsRequest
        peer.setKeychainDefaults(data, requireTouchID: requireTouchID, approvalRevision: approvalRevision) { [weak self] error in
            Task { @MainActor in
                guard let self, self.settingsRequest == id else { return }
                if let error { self.settingsFailed(error); return }
                AppPreferences.flashAutomaticApprovals = flash
                MajorUpgradePolicy.enabled = deferMajorUpgrades
                self.settingsBusy = false
                self.advance()
            }
        }
    }
    @objc private func showManualMigrationDetails() {
        if packagePopover.isShown { packagePopover.close(); return }
        let controller = NSViewController()
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 340, height: 320))
        scroll.hasVerticalScroller = true
        let text = NSTextView(frame: scroll.bounds)
        text.isEditable = false; text.isSelectable = true
        text.font = .systemFont(ofSize: 13)
        let configuration = "Packages look for configuration in /etc. IrnBru leaves /etc alone and installs templates in /opt/bru/etc. Compare your Homebrew settings with those templates before copying settings into /etc. Upgrades preserve edited templates and save new defaults alongside them with a .default suffix."
        text.string = ([configuration] + discovery.notes).joined(separator: "\n\n")
        text.textContainerInset = NSSize(width: 12, height: 12)
        text.isVerticallyResizable = true; text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.setAccessibilityLabel("Manual migration details")
        scroll.documentView = text
        text.sizeToFit()
        controller.view = scroll
        packagePopover.contentViewController = controller
        packagePopover.show(relativeTo: packageInfo.bounds, of: packageInfo, preferredEdge: .maxY)
    }
    func beginMigrationProgress(count: Int, credentialToolsOnly: Bool = false) {
        migrating = true; migrationID = UUID()
        migrationProgress.begin(count: count, credentialToolsOnly: credentialToolsOnly)
        render()
    }
    func reportMigrationProgress(_ message: String) {
        guard migrating else { return }
        migrationProgress.report(message)
    }
    @concurrent private static func moveHomebrewToTrash(_ inode: UInt64, names: [String]) async throws -> Bool {
        let current = OnboardingDiscovery.scan(paths: [])
        guard current.homebrewInode == inode else { throw InstallError.message("Homebrew changed during migration.") }
        let remaining = Set(current.formulae + current.credentialPackages).subtracting(names)
        if current.canTrashPrefix, remaining.isEmpty {
            try await LifecycleConnection.trashHomebrew(inode)
            return true
        }
        return false
    }

    private func migratePackages(_ names: [String], hardenedToolsOnly: Bool, moveToTrash: Bool) {
        guard !names.isEmpty else { return }
        beginMigrationProgress(count: names.count, credentialToolsOnly: hardenedToolsOnly)
        // Core packages share a dependency plan. Each tap needs its own consent
        // and its own installer job, including any follow-up download reviews.
        var core: [String] = [], taps: [String] = []
        for name in names {
            if SandboxedFormula.storeName(for: name) == nil { core.append(name) }
            else { taps.append(name) }
        }
        let groups = (core.isEmpty ? [] : [core]) + taps.map { [$0] }

        submitMigration(MigrationQueue(count: names.count, groups: groups, hardenedToolsOnly: hardenedToolsOnly, moveToTrash: moveToTrash))
    }

    private struct MigrationQueue {
        let count: Int
        let groups: [[String]]
        let hardenedToolsOnly: Bool
        let moveToTrash: Bool
    }

    private func submitMigration(_ queue: MigrationQueue, index: Int = 0, installed: Set<String> = [], failed: Bool = false) {
        let groups = queue.groups
        let group = groups[index]
        migrationID = UUID()
        let id = migrationID
        if groups.count > 1 {
            let subject = SandboxedFormula.storeName(for: group[0]) == nil ? "Homebrew core" : group[0]
            migrationProgress.count.stringValue = "Request \(index + 1) of \(groups.count) · \(subject) · \(installed.count) of \(queue.count) installed"
            reportMigrationProgress("Preparing \(subject)…")
        }
        install(group.map(MigrationCheck.storeName).joined(separator: "\n")) { [weak self] result, failure in
            Task { @MainActor in
                guard let self, self.migrationID == id else { return }
                let completed = Set(result?.components(separatedBy: "\n") ?? [])
                let successes = Set(group.filter { completed.contains(MigrationCheck.storeName($0)) })
                let canceled = failure == InstallError.canceled.localizedDescription
                let failures = failure.flatMap { MigrationCheck.preparationFailures($0, requested: group[...]) }
                if !queue.hardenedToolsOnly {
                    if !canceled || groups.count > 1 { self.chosePackages = true }
                    for name in group where !successes.contains(name) {
                        if canceled { self.migrationFailures[name] = nil }
                        else if let failures { self.migrationFailures[name] = failures[name] }
                        else { self.migrationFailures[name] = failure ?? "Installation did not complete." }
                    }
                }
                let total = installed.union(successes)
                let didFail = failed || failure != nil || successes.count != group.count
                if groups.count > 1 {
                    for name in group {
                        self.reportMigrationProgress(total.contains(name) ? "Installed \(name)" : "Skipped \(name)")
                    }
                }
                if index + 1 < groups.count {
                    self.submitMigration(queue, index: index + 1, installed: total, failed: didFail)
                } else if total.isEmpty && groups.count == 1 {
                    if let failures { self.reviewMigrationFailures(failures) }
                    else { self.migrationFailed(failure ?? "Installation did not complete.") }
                } else {
                    await self.finishMigration(total, queue: queue, failed: didFail)
                }
            }
        }
    }

    private func finishMigration(_ installed: Set<String>, queue: MigrationQueue, failed: Bool) async {
        migrationID = UUID()
        let id = migrationID
        installedDuringSetup.formUnion(installed.compactMap { name in
            guard let package = ManagedPackage(installName: name), package != .jq else { return nil }
            return package.rawValue
        })
        migratedPackages.formUnion(installed)
        if !installed.isEmpty, uninstallRequested, !queue.hardenedToolsOnly {
            reportMigrationProgress("Uninstalling migrated formulae with Homebrew…")
            let report = await uninstallHomebrew(discovery.brewPrefixes, installed)
            guard migrationID == id else { return }
            cleanupNotes += report.notes
            uninstallFailed = uninstallFailed || report.failed
        }
        if queue.moveToTrash, !queue.hardenedToolsOnly, let inode = discovery.homebrewInode {
            cleanupApproved.formUnion(installed)
            let complete = !failed && !uninstallFailed && discovery.canTrashPrefix &&
                Set(discovery.formulae + discovery.credentialPackages).isSubset(of: cleanupApproved)
            if complete {
                reportMigrationProgress("Moving Homebrew to the Trash…")
                do {
                    homebrewTrashed = try await trashHomebrew(inode, cleanupApproved.sorted())
                    if !homebrewTrashed { cleanupNotes.append("Homebrew stayed in place.") }
                } catch { cleanupNotes.append("Homebrew cleanup failed: " + error.localizedDescription) }
                guard migrationID == id else { return }
            } else {
                cleanupNotes.append("Homebrew stayed in place.")
            }
        }
        packageCheckboxes.removeAll { installed.contains($0.title) }
        migrating = false
        migrationProgress.stop()
        advance()
    }

    func reviewMigrationFailures(_ failures: [String: String]) {
        migrating = false
        migrationProgress.stop()
        render()
        let alert = NSAlert()
        alert.messageText = failures.count == 1 ? "1 selected package can’t be migrated" : "\(failures.count) selected packages can’t be migrated"
        alert.informativeText = "Review the reasons below. You can edit your selection or deselect these packages together."
        let details = NSTextView()
        details.isEditable = false
        details.font = .systemFont(ofSize: NSFont.systemFontSize)
        details.string = Dictionary(grouping: failures.keys, by: { failures[$0]! }).map { reason, names in
            names.sorted().joined(separator: ", ") + " — " + reason
        }.sorted().joined(separator: "\n\n")
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 420, height: min(240, 72 * failures.count)))
        scroll.hasVerticalScroller = true
        details.frame = scroll.contentView.bounds
        details.autoresizingMask = [.width]
        details.textContainer?.widthTracksTextView = true
        scroll.documentView = details
        alert.accessoryView = scroll
        alert.addButton(withTitle: "Edit Selection")
        alert.addButton(withTitle: "Deselect Failed Packages")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertSecondButtonReturn, let self else { return }
            for box in self.packageCheckboxes where failures[box.title] != nil { box.state = .off }
            self.updateMigrationControls()
        }
    }
}

@MainActor private final class OnboardingDocument: NSView {
    override var isFlipped: Bool { true }
}

@MainActor private final class OnboardingArt: NSImageView {
    init(mural: Bool = false) {
        super.init(frame: .zero)
        image = NSImage(contentsOf: Bundle.module.url(forResource: mural ? "OnboardingMural" : "Onboarding", withExtension: "png")!)
        imageScaling = .scaleProportionallyUpOrDown
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        heightAnchor.constraint(equalToConstant: mural ? 170 : 150).isActive = true
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { nil }
}
