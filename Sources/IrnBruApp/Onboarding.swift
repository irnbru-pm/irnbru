import AppKit
import SwiftUI
import IrnBruCore
import IrnBruAuthorization
import IrnBruInstallation
import ServiceManagement
import LocalAuthentication

struct OnboardingProgress {
    enum Step: String, CaseIterable {
        case welcome, paranoia, homebrew, tools, finish
        var title: String {
            switch self {
            case .welcome: "Welcome to IrnBru"
            case .paranoia: "Configure your Paranoia"
            case .homebrew: "Migrate from Homebrew"
            case .tools: "Migrate Credentials"
            case .finish: "Onboarding Complete"
            }
        }
    }
    let defaults: UserDefaults
    var shouldPresent: Bool { !defaults.bool(forKey: "onboardingDismissed") }
    var step: Step {
        get {
            let stored = defaults.string(forKey: "onboardingStep") ?? ""
            return Step(rawValue: stored) ?? .welcome
        }
        nonmutating set { defaults.set(newValue.rawValue, forKey: "onboardingStep") }
    }
    var choices: SetupChoices {
        get {
            guard let data = defaults.data(forKey: "onboardingChoices"),
                  let value = try? JSONDecoder().decode(SetupChoices.self, from: data) else { return SetupChoices(.sensible) }
            return value
        }
        nonmutating set { defaults.set(try? JSONEncoder().encode(newValue), forKey: "onboardingChoices") }
    }
    // This is a draft for review, never authorization to install or remove anything.
    struct MigrationDraft: Codable {
        let names: [String]
        let cleanup: MigrationCleanup
    }
    var awaitingHelper: MigrationDraft? {
        get {
            guard let data = defaults.data(forKey: "onboardingPendingMigration") else { return nil }
            return try? JSONDecoder().decode(MigrationDraft.self, from: data)
        }
        nonmutating set {
            defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "onboardingPendingMigration")
        }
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
    var managedCaskTokens: [String: Set<String>] = [:]
    var postHogTapPrefixes = Set<String>()
    func selectedCasks(prefix: String, installed: Set<String>) -> Set<String> {
        (managedCaskTokens[prefix] ?? []).filter { token in
            guard let tool = ManagedPackage(installName: token) else { return false }
            return installed.contains(tool.packageName)
        }
    }
    var includesGoogleCloud: Bool {
        managedCaskTokens.values.contains { $0.contains { ManagedPackage(installName: $0) == .gcloud } }
    }
    var homebrewInode: UInt64?
    var intelHomebrewInode: UInt64?
    var brewPrefixes: [String: UInt64] {
        ["/opt/homebrew": homebrewInode, "/usr/local": intelHomebrewInode].compactMapValues { $0 }
    }
    var hasAutomicVaultTap = false

    var hasTrashCaveats: Bool { hasAutomicVaultTap || !notes.isEmpty }

    func coversTrashReview(_ current: Self) -> Bool {
        current.homebrewInode == homebrewInode &&
        (!current.hasAutomicVaultTap || hasAutomicVaultTap) &&
        Set(current.notes).isSubset(of: notes) &&
        Set(current.formulae + current.credentialPackages).isSubset(of: formulae + credentialPackages) &&
        current.indirectDependencies.isSubset(of: indirectDependencies)
    }

    func trashWarning(migrated: Set<String>, loginShell: String?) -> String? {
        var warnings: [String] = []
        let skipped = Set(formulae + credentialPackages).subtracting(migrated).sorted()
        if !skipped.isEmpty {
            let examples = skipped.prefix(5).joined(separator: ", ")
            warnings.append("You’ll lose access to skipped packages under /opt/homebrew, including " + examples + (skipped.count > 5 ? " and \(skipped.count - 5) more." : "."))
        }
        if !notes.isEmpty {
            warnings.append("These items need manual migration.\n" + notes.prefix(4).joined(separator: "\n") +
                            (notes.count > 4 ? "\n… and \(notes.count - 4) more." : ""))
        }
        if notes.contains(where: { $0.hasSuffix("cask") }) {
            warnings.append("Many apps installed through Homebrew Cask update themselves. Others will need manual updates. Apps that depend on Homebrew may stop working.")
        }
        if hasAutomicVaultTap { warnings.append("Moving Homebrew can break your Automic Vault setup.") }
        if let loginShell, loginShell.hasPrefix("/opt/homebrew/") ||
            URL(fileURLWithPath: loginShell).resolvingSymlinksInPath().path.hasPrefix("/opt/homebrew/") {
            warnings.insert("Your login shell is \(loginShell). Change it before moving Homebrew or new terminal sessions may fail.", at: 0)
        }
        guard !warnings.isEmpty else { return nil }
        warnings.append("The entire /opt/homebrew folder, including configuration and data, will move to the Trash.")
        return warnings.joined(separator: "\n\n")
    }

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

    private static func original(_ package: ManagedPackage, paths: [String]) -> String? {
        let names: [String]
        switch package {
        case .cf: names = ["cloudflare"] // cf can also be Cloud Foundry.
        case .fly: names = ["flyctl"]
        case .vercel: names = ["vercel", "vc"]
        default: names = [package.rawValue]
        }
        for directory in paths where directory.hasPrefix("/") {
            for name in names {
                let url = URL(fileURLWithPath: directory).appendingPathComponent(name)
                guard let path = realpath(url.path, nil) else { continue }
                defer { free(path) }
                guard let resolved = String(validatingCString: path),
                      !resolved.lowercased().hasPrefix("/opt/bru/"), !url.path.lowercased().hasPrefix("/opt/bru/"),
                      resolved.rangeOfCharacter(from: .controlCharacters) == nil,
                      FileManager.default.isExecutableFile(atPath: resolved),
                      (try? URL(fileURLWithPath: resolved).resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                return resolved
            }
        }
        return nil
    }

    static func scan(prefixes: [String] = ["/opt/homebrew", "/usr/local"],
                     paths: [String] = (ProcessInfo.processInfo.environment["PATH"] ?? "").components(separatedBy: ":") + ["/opt/homebrew/bin", "/usr/local/bin", "/opt/bru/bin"]) -> Self {
        let fm = FileManager.default
        let tools = ManagedPackage.allCases.filter {
            $0 != .jq && original($0, paths: paths) != nil
        }.map(\.rawValue).sorted()
        var formulae = Set<String>(), dependencies = Set<String>(), explicit = Set<String>(), notes: [String] = []
        var credentialPackages = Set<String>(), managedCasks = Set<String>()
        var postHogTapPrefixes = Set<String>()
        var managedCaskTokens: [String: Set<String>] = [:]
        var hasAutomicVaultTap = false
        func offerCore(_ name: String) {
            if let package = ManagedPackage(installName: name), package != .jq { credentialPackages.insert(name) }
            else { formulae.insert(name) }
        }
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
            var required = Set<String>()
            var possibleRoots = Set<String>()
            func recordDependencies(_ rows: [[String: Any]]) {
                for row in rows {
                    if let name = row["full_name"] as? String { required.insert((name as NSString).lastPathComponent) }
                }
            }
            // Allow only reviewed cask tokens from the official tap.
            let caskroom = prefix + "/Caskroom"
            var casks: [String] = []
            if fm.fileExists(atPath: caskroom) {
                do { casks = try fm.contentsOfDirectory(atPath: caskroom).sorted() }
                catch { notes.append("Could not read \(caskroom): \(error.localizedDescription)") }
            }
            for token in casks where token != ".DS_Store" {
                let receipt = URL(fileURLWithPath: prefix).appendingPathComponent("Caskroom/\(token)/.metadata/INSTALL_RECEIPT.json")
                let fields = (try? Data(contentsOf: receipt)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                if let runtime = fields?["runtime_dependencies"] as? [String: Any],
                   let rows = runtime["formula"] as? [[String: Any]] { recordDependencies(rows) }
                if let fields, isAutomicVault(fields) {
                    hasAutomicVaultTap = true
                    continue
                }
                if ["gcloud-cli", "google-cloud-sdk", "vercel", "azure-cli"].contains(token),
                   let package = ManagedPackage(installName: token),
                   (fields?["source"] as? [String: Any])?["tap"] as? String == "homebrew/cask" {
                    managedCasks.insert(package.packageName)
                    managedCaskTokens[prefix, default: []].insert(token)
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
            let linked = HomebrewMigration.linkedCommands(in: prefix)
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
                    for receipt in receipts {
                        if let rows = receipt["runtime_dependencies"] as? [[String: Any]] { recordDependencies(rows) }
                    }
                    // Cleanup moves whole racks, so retain every version if any belongs to AV.
                    if receipts.contains(where: isAutomicVault) {
                        hasAutomicVaultTap = true
                        continue
                    }
                    if receipts.count != versions.count {
                        notes.append("\(name): unreadable installation receipt; review manually.")
                    }
                    if linked[name] != nil || receipts.contains(where: { $0["installed_on_request"] as? Bool == true }) {
                        explicit.insert(name)
                        guard receipts.count == versions.count else { continue }
                        let taps = receipts.compactMap { ($0["source"] as? [String: Any])?["tap"] as? String }
                        guard let tap = taps.first, taps.count == receipts.count, taps.allSatisfy({ $0 == tap }) else {
                            notes.append("\(name): missing or conflicting tap information; review manually.")
                            continue
                        }
                        let qualified = tap + "/" + name
                        if qualified == "posthog/tap/hog", hasGitHubOrigin(tap, prefix: prefix) {
                            postHogTapPrefixes.insert(prefix)
                            offerCore(name)
                        } else if tap == "homebrew/core", !name.hasPrefix("formula.") {
                            offerCore(name)
                        } else if tap != "homebrew/core", SandboxedFormula.storeName(for: qualified) != nil {
                            if hasGitHubOrigin(tap, prefix: prefix) { formulae.insert(qualified) }
                            else { notes.append("\(qualified): could not verify the GitHub tap origin; migrate manually.") }
                        } else { notes.append("\(name): unsupported formula or tap name; migrate manually.") }
                    } else if !receipts.isEmpty && receipts.count == versions.count && receipts.allSatisfy({
                        $0["installed_on_request"] as? Bool == false || $0["installed_as_dependency"] as? Bool == true
                    }) {
                        dependencies.insert(name)
                        // Former dependencies can outlive the package that pulled them in.
                        // Offer these as roots so removal requires an explicit migration selection.
                        if !name.hasPrefix("formula."), receipts.allSatisfy({
                            ($0["source"] as? [String: Any])?["tap"] as? String == "homebrew/core"
                                && $0["runtime_dependencies"] is [[String: Any]]
                        }), versions.contains(where: HomebrewMigration.hasCommand) { possibleRoots.insert(name) }
                    } else { notes.append("\(name): installation reason unavailable; review manually.") }
                }
                for name in possibleRoots.subtracting(required) {
                    explicit.insert(name)
                    offerCore(name)
                }
            } catch { notes.append("Could not read \(cellar.path): \(error.localizedDescription)") }
        }
        return Self(tools: tools, formulae: formulae.sorted(), notes: notes, indirectDependencies: dependencies.subtracting(explicit), credentialPackages: credentialPackages.union(managedCasks).sorted(),
                    caskOnlyPackages: managedCasks.subtracting(credentialPackages), managedCaskTokens: managedCaskTokens, postHogTapPrefixes: postHogTapPrefixes,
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
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 524), styleMask: [.titled], backing: .buffered, defer: false)
    private let progress: OnboardingProgress
    private let discovery: OnboardingDiscovery
    private let peer: () -> EngineService?
    typealias InstallReply = @Sendable (String?, String?) -> Void
    private let install: (String, @escaping InstallReply) -> Void
    private let enableHelper: () -> Void
    private let shell: OnboardingShell?
    private var shellTask: Task<Void, Never>?
    private let skip = NSButton(title: "Skip", target: nil, action: nil)
    private let finished: () -> Void
    private let content = NSStackView()
    private let model = SetupModel()
    private lazy var tour = NSHostingView(rootView: OnboardingTour(model: model))
    private lazy var manualInfo = makePackageInfo()
    private let heading = NSTextField(wrappingLabelWithString: "")
    private let scroll = NSScrollView()
    private var canReviewMigration: Bool { !packageCheckboxes.isEmpty || !remainingPackages.isEmpty }
    private var remainingPackages: [String] {
        discovery.credentialPackages.filter { !migratedPackages.contains($0) }
    }
    private weak var pickerAction: NSButton?
    private let ssoSignIns: () -> [AWSProfiles.SignIn]
    private let canImport: (ManagedPackage) -> Bool
    private let hasLogin: (ManagedPackage) -> Bool
    private var credentials: CredentialMigrationReview?
    private let back = NSButton(image: NSImage(systemSymbolName: "chevron.backward", accessibilityDescription: "Back")!, target: nil, action: nil)
    private let next = NSButton(title: "Continue", target: nil, action: nil)
    private let closeButton = NSWindow.standardWindowButton(.closeButton, for: [.titled, .closable])!
    private var helperEnabled = false
    private var helperChecking = false
    private var helperBusy = false
    private var afterHelperSetup: (() -> Void)?
    private var currentTouchID = false
    private var settingsBusy = false
    private var settingsRequest = UUID()
    let migrationProgress = MigrationProgressView()
    private let selectPackages = NSButton(title: "", target: nil, action: nil)
    private let infoPopover = NSPopover()
    private var packageCheckboxes: [NSButton] = []
    private let uninstallHomebrew: (OnboardingDiscovery, Set<String>, HomebrewCleanup.Progress) async -> HomebrewCleanup.Report
    private var cleanupSelection = MigrationCleanup.uninstall
    private var uninstallFailed = false
    private let trashHomebrew: (UInt64, OnboardingDiscovery) async throws -> Bool
    private var migrationFailures: [String: String] = [:]
    private var removedPackages = Set<String>()
    private var cleanupNotes: [String] = []
    private var migratedPackages = Set<String>()
    private var homebrewTrashed = false
    private enum MigrationPhase { case choosing, migrating, results }
    private var migrationPhase: MigrationPhase = .choosing
    private var migrating: Bool { migrationPhase == .migrating }
    var showingResults: Bool { progress.step == .homebrew && migrationPhase == .results }
    private var migrationID = UUID()
    private var steps: [OnboardingProgress.Step] { OnboardingProgress.steps(hasTools: credentials != nil) }
    init(peer: @escaping () -> EngineService?, install: @escaping (String, @escaping InstallReply) -> Void, enableHelper: @escaping () -> Void,
         shell: OnboardingShell? = nil, defaults: UserDefaults = .standard, discovery: OnboardingDiscovery = .scan(),
         hasLogin: @escaping (ManagedPackage) -> Bool = MigrationLogin().contains,
         ssoSignIns: @escaping () -> [AWSProfiles.SignIn] = MigrationLogin().ssoSignIns,
         canImport: @escaping (ManagedPackage) -> Bool = MigrationLogin().canImport,
         uninstallHomebrew: @escaping (OnboardingDiscovery, Set<String>, HomebrewCleanup.Progress) async -> HomebrewCleanup.Report = HomebrewCleanup.uninstall,
         trashHomebrew: @escaping (UInt64, OnboardingDiscovery) async throws -> Bool = Onboarding.moveHomebrewToTrash, finished: @escaping () -> Void) {
        self.shell = shell
        self.peer = peer; self.install = install; self.enableHelper = enableHelper; self.finished = finished
        self.hasLogin = hasLogin
        self.ssoSignIns = ssoSignIns
        self.canImport = canImport
        self.trashHomebrew = trashHomebrew
        self.uninstallHomebrew = uninstallHomebrew
        progress = OnboardingProgress(defaults: defaults); self.discovery = discovery
        super.init()
        window.title = "IrnBru Onboarding"; window.isReleasedWhenClosed = false
        window.autorecalculatesKeyViewLoop = true
        let root = NSView(); window.contentView = root
        let saved = progress.choices
        model.choices = SetupChoices(saved.preset, touchID: saved.touchID)
        model.touchIDChanged = { [weak self] in self?.updateNextSymbol() }
        model.touchIDAvailable = LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        scroll.verticalScrollElasticity = .none
        scroll.horizontalScrollElasticity = .none
        scroll.hasVerticalScroller = true; scroll.drawsBackground = false
        content.orientation = .vertical; content.alignment = .leading; content.spacing = 14
        let document = OnboardingDocument()
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        document.addSubview(content)
        heading.font = .systemFont(ofSize: 28, weight: .bold)
        heading.alignment = .center
        back.title = "Back"; back.imagePosition = .imageLeading
        back.toolTip = "Back"; back.setAccessibilityLabel("Back")
        next.imagePosition = .imageTrailing
        skip.target = self
        for button in [back, next, skip] {
            button.controlSize = .large
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 96).isActive = true
            button.font = .systemFont(ofSize: 14, weight: .semibold)
        }
        closeButton.toolTip = "Close setup"; closeButton.setAccessibilityLabel("Close setup")
        back.target = self; back.action = #selector(goBack)
        next.target = self; next.action = #selector(goNext); next.keyEquivalent = "\r"
        closeButton.target = self; closeButton.action = #selector(dismissSetup)
        selectPackages.target = self; selectPackages.action = #selector(togglePackageSelection)
        packageCheckboxes = discovery.formulae.map { name in
            let checkbox = NSButton(checkboxWithTitle: name, target: self, action: #selector(updateMigrationControls))
            checkbox.state = model.choices.preset.recommends(name) ? .on : .off
            return checkbox
        }
        infoPopover.behavior = .transient
        tour.sizingOptions = []
        let footer = NSStackView(views: [back, NSView(), manualInfo, skip, next])
        footer.spacing = 12
        for view in [tour, closeButton, heading, scroll, footer] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        content.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            tour.topAnchor.constraint(equalTo: root.topAnchor),
            tour.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            tour.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            tour.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            closeButton.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            closeButton.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            heading.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            heading.topAnchor.constraint(equalTo: root.topAnchor, constant: 28),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 64),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -64),
            scroll.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 18),
            scroll.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -30),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            content.leadingAnchor.constraint(equalTo: document.leadingAnchor), content.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            content.topAnchor.constraint(equalTo: document.topAnchor), content.bottomAnchor.constraint(equalTo: document.bottomAnchor),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
            footer.centerYAnchor.constraint(equalTo: root.bottomAnchor, constant: -35)
        ])
        if progress.step == .homebrew, let draft = progress.awaitingHelper, !draft.names.isEmpty {
            let selected = Set(draft.names)
            model.excluded = Set(remainingPackages).subtracting(selected)
            for box in packageCheckboxes { box.state = selected.contains(box.title) ? .on : .off }
            cleanupSelection = draft.cleanup
        }
        if progress.step == .tools {
            // A restored wizard never resumes a pending migration without selection.
            progress.step = .homebrew
        }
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
        updateHelperStatus()
        if afterHelperSetup != nil { return }
        Self.showError(message, in: window)
    }
    func disconnected(_ message: String) {
        settingsRequest = UUID(); settingsBusy = false
        credentials?.disconnected()
        updateMigrationControls()
        if afterHelperSetup != nil { return }
        updateHelperStatus()
        if migrating {
            migrationFailed("Connection lost. An approved installation may have completed. Check Packages before retrying.")
        } else {
            Self.showError(message, in: window)
        }
    }
    private func migrationFailed(_ message: String) {
        migrationID = UUID()
        migrationPhase = .choosing
        migrationProgress.stop()
        render()
        if message != InstallError.canceled.localizedDescription { Self.showError(message, in: window) }
    }
    func updateHelperStatus() {
        updateHelperControls(status: SMAppService.daemon(plistName: "dev.mxcl.irnbru.bru-installer.plist").status)
    }
    func setHelperChecking(_ checking: Bool) {
        helperChecking = checking
        updateHelperProgress()
    }
    func setHelperBusy(_ busy: Bool) {
        helperBusy = busy
        updateHelperStatus()
    }
    private func updateHelperProgress() {
        if !helperBusy && !helperChecking && helperEnabled, let action = afterHelperSetup {
            afterHelperSetup = nil
            progress.awaitingHelper = nil
            action()
        }
        updateMigrationControls()
    }
    func cancelHelperSetup() {
        afterHelperSetup = nil
        progress.awaitingHelper = nil
        updateMigrationControls()
    }

    func resumeHelperSetup() {
        guard afterHelperSetup == nil else { return }
        if progress.step == .finish {
            withHelper {}
        } else if progress.step == .homebrew, let draft = progress.awaitingHelper {
            withHelper { [weak self] in
                guard let self else { return }
                if draft.names.isEmpty { self.advance() }
                else if self.canReviewMigration { self.chooseMigration() }
            }
        }
    }
    func updateHelperControls(status: SMAppService.Status, setupComplete: Bool = InstallerUpdate.setupComplete) {
        helperEnabled = status == .enabled && setupComplete
        updateHelperProgress()
    }

    private func add(_ view: NSView) {
        content.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
    }
    private func note(_ text: String) {
        add(GlossaryLabel(text, color: .secondaryLabelColor))
    }
    private func updateNextSymbol() {
        let fingerprint = progress.step == .paranoia && model.touchIDAvailable && (currentTouchID || model.choices.touchID)
        next.image = fingerprint ? NSImage(systemSymbolName: "touchid", accessibilityDescription: "Touch ID") : NSImage(systemSymbolName: "return", accessibilityDescription: nil)
        next.setAccessibilityHelp(fingerprint ? "Requires Touch ID" : nil)
    }
    private func checkShell(_ edit: OnboardingShell.Edit? = nil) {
        guard let shell else { return }
        model.shell = edit == nil ? .checking : .updating
        shellTask = Task { [weak self] in
            let result: OnboardingShell.State
            if let edit {
                let applied = await edit.apply()
                let verified = applied ? await shell.check() : .failed
                result = verified == .ready ? .ready : .failed
            } else {
                result = await shell.check()
            }
            guard !Task.isCancelled, let self else { return }
            self.model.shell = result
            self.render()
        }
    }

    @objc private func skipShellEdit() {
        model.shell = .fallback
        render()
    }

    private func render(goingBack: Bool = false) {
        let step = progress.step
        let details = migrating || showingResults || step == .tools
        let changingPage = model.step != step || model.showingDetails != details
        let animate = (changingPage || step == .finish) && window.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let oldWidth = next.frame.width
        let appearing = [back, skip, manualInfo, heading, scroll].filter(\.isHidden)
        if changingPage { model.goingBack = goingBack }
        infoPopover.close()
        for view in content.arrangedSubviews {
            content.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        if step == .finish, model.step != .finish {
            checkShell()
        } else if step != .finish {
            shellTask?.cancel()
            model.shell = .fallback
        }
        model.step = step
        updateNextSymbol()
        if step == .paranoia, model.touchIDAvailable {
            peer()?.approvalRequiresTouchID { [weak self] required in
                Task { @MainActor in
                    guard let self, self.progress.step == .paranoia else { return }
                    self.currentTouchID = required
                    self.updateNextSymbol()
                }
            }
        }
        model.showingDetails = details
        heading.isHidden = !model.showingDetails
        scroll.isHidden = !model.showingDetails
        back.isHidden = step == .welcome
        heading.stringValue = migrating ? "Migrating Packages" : step.title
        updateMigrationControls()
        switch step {
        case .welcome, .paranoia, .finish: break
        case .homebrew where showingResults:
            showMigrationResults()
        case .homebrew:
            if migrating {
                add(migrationProgress)
                break
            }
            model.tools = remainingPackages
            model.excluded.formIntersection(remainingPackages)
            model.packageCount = packageCheckboxes.count
            model.selectedPackages = packageCheckboxes.filter { $0.state == .on }.count
        case .tools:
            if let credentials { add(credentials.views) }
        }
        window.recalculateKeyViewLoop()
        next.tintProminence = .primary
        if step != .tools {
            next.imagePosition = .imageTrailing
            next.keyEquivalent = "\r"
        }
        if case .offer = model.shell {
            // Editing a startup file requires a deliberate click or keyboard selection.
            next.keyEquivalent = ""
            next.imagePosition = .noImage
        }
        window.contentView?.layoutSubtreeIfNeeded()
        scroll.contentView.scroll(to: .zero)
        guard animate else { return }

        // AppKit lays out the new title immediately. Animate its presentation
        // from the old width so the trailing edge stays pinned throughout.
        if next.frame.width != oldWidth, oldWidth > 0, next.frame.width > 0 {
            let scale = oldWidth / next.frame.width
            let transform = CATransform3DMakeTranslation(next.frame.width - oldWidth, 0, 0)
            animateEntrance(next, from: CATransform3DScale(transform, scale, 1, 1))
        }
        for view in appearing where !view.isHidden {
            let travel = view is NSButton ? 0 : model.pageTravel
            animateEntrance(view, from: CATransform3DMakeTranslation(travel, 0, 0))
        }
    }

    private func animateEntrance(_ view: NSView, from transform: CATransform3D) {
        view.wantsLayer = true
        let slide = CABasicAnimation(keyPath: "transform")
        slide.fromValue = transform
        slide.toValue = CATransform3DIdentity
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = view === next ? 0.65 : 0
        fade.toValue = 1
        for animation in [slide, fade] {
            animation.duration = OnboardingTour.pageDuration
            animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.3, 1)
            view.layer?.add(animation, forKey: animation.keyPath)
        }
    }

    private func showMigrationResults() {
        heading.stringValue = "Migration Results"
        let remaining = Set(discovery.formulae + discovery.credentialPackages).subtracting(migratedPackages)
        let failed = migrationFailures.filter { remaining.contains($0.key) }
        var cleanup = cleanupNotes
        if homebrewTrashed {
            cleanup.append("Homebrew is in your Trash. You can find its configuration and data in the homebrew folder there.")
        } else if discovery.hasAutomicVaultTap {
            cleanup.append("Homebrew was kept for Automic Vault.")
        }
        if uninstallFailed { note("Some packages couldn’t be removed from Homebrew. See Cleanup for details.") }
        add(MigrationReportView(installed: migratedPackages, skipped: remaining.subtracting(failed.keys),
                                failures: failed, manual: discovery.notes, cleanup: cleanup, removed: removedPackages))
        if !failed.isEmpty {
            add(NSButton(title: "Review Remaining Packages…", target: self, action: #selector(reviewRemaining)))
        }
    }

    @objc private func skipMigration() {
        confirmSelection([]) { [weak self] names in
            guard let self else { return }
            if names.isEmpty { self.finishWithoutMigration() }
            else { self.installAfterApproval(names, hardenedToolsOnly: true, cleanup: .keep) }
        }
    }
    @objc private func reviewRemaining() {
        goBack()
        chooseMigration()
    }

    private func chooseMigration() {
        guard !migrating, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = "Choose packages to migrate"
        alert.informativeText = "Select the packages you’d like to migrate. Dependencies are installed automatically. Supported casks include Google Cloud CLI, Azure CLI and Vercel."
        let tools = remainingPackages.map {
            let box = NSButton(checkboxWithTitle: $0, target: self, action: #selector(updateMigrationControls))
            box.state = model.excluded.contains($0) ? .off : .on
            return box
        }
        let boxes = packageCheckboxes + tools
        let originalSelection = boxes.map(\.state)
        let footer = NSStackView(views: [selectPackages, NSView()])
        selectPackages.controlSize = .small
        if discovery.indirectDependencyCount > 0 {
            let count = NSTextField(labelWithString: "\(discovery.indirectDependencyCount) other Homebrew dependencies")
            count.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            count.textColor = .secondaryLabelColor
            footer.addArrangedSubview(count)
        }
        footer.addArrangedSubview(makePackageInfo())
        let table = MigrationPackageTable(boxes: boxes, footer: footer)
        if !discovery.brewPrefixes.isEmpty, !homebrewTrashed {
            table.addCleanupMenu(selection: cleanupSelection, canTrash: discovery.homebrewInode != nil,
                                 includesGoogleCloud: discovery.includesGoogleCloud)
        }
        alert.accessoryView = table
        let action = alert.addButton(withTitle: "Migrate")
        alert.addButton(withTitle: "Cancel")
        pickerAction = action
        pickerBoxes = boxes
        updateMigrationControls()
        alert.beginSheetModal(for: window) { [weak self] result in
            guard let self else { return }
            self.pickerBoxes = []; self.pickerAction = nil
            guard result == .alertFirstButtonReturn else {
                for (box, state) in zip(boxes, originalSelection) { box.state = state }
                return
            }
            let cleanup = table.cleanup
            let names = boxes.filter { $0.state == .on }.map(\.title)
            self.confirmSelection(names) { [weak self] selected in
                guard let self else { return }
                self.model.excluded = Set(self.remainingPackages).subtracting(selected)
                self.installAfterApproval(selected, hardenedToolsOnly: Set(selected).isSubset(of: self.remainingPackages), cleanup: cleanup)
            }
        }
    }

    private func confirmSelection(_ names: [String], proceed: @escaping ([String]) -> Void) {
        var seen = Set((names + Array(migratedPackages)).compactMap(ManagedPackage.init(installName:)))
        let omitted = remainingPackages.filter { name in
            guard let tool = ManagedPackage(installName: name), seen.insert(tool).inserted else { return false }
            return hasLogin(tool)
        }
        guard !omitted.isEmpty else { proceed(names); return }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = omitted.count == 1
            ? "Are you sure you want to skip \(omitted[0])?"
            : "Are you sure you want to skip these signed-in tools?"
        alert.informativeText = """
        IrnBru found saved credentials for \(omitted.formatted(.list(type: .and))).

        Other apps or scripts may be able to use these credentials. Include these tools to set up protected logins after installation.
        """
        alert.addButton(withTitle: omitted.count == 1 ? "Include \(omitted[0])" : "Include Signed-In Tools")
        alert.addButton(withTitle: "Skip Anyway")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            switch response {
            case .alertFirstButtonReturn: proceed(names + omitted)
            case .alertSecondButtonReturn: proceed(names)
            default: break
            }
        }
    }

    private func installAfterApproval(_ names: [String], hardenedToolsOnly: Bool, cleanup: MigrationCleanup) {
        cleanupSelection = cleanup
        if !helperEnabled {
            progress.awaitingHelper = .init(names: names, cleanup: cleanup)
        }
        withHelper { [weak self] in
            self?.migratePackages(names, hardenedToolsOnly: hardenedToolsOnly, cleanup: cleanup)
        }
    }

    private func reviewCredentials(_ installed: Set<String>) {
        let tools = Set(installed.compactMap(ManagedPackage.init(installName:))).subtracting([.jq])
        guard !tools.isEmpty else { return }
        let signIns = tools.contains(.aws) ? ssoSignIns() : []
        let review = CredentialMigrationReview(tools: tools.sorted { $0.name < $1.name }, canImport: canImport, signIns: signIns, hasLogin: hasLogin) { [weak self] items, remove, reply in
            guard let helper = self?.peer() else { reply([], "Reconnect to IrnBru Helper and retry."); return }
            let batch = CredentialBatch(items: items, removeOriginals: remove)
            guard let data = try? JSONEncoder().encode(batch) else { reply([], "Couldn’t prepare the import."); return }
            helper.migrateToolCredentials(data) { data, error in
                let outcomes = data.flatMap { try? JSONDecoder().decode([CredentialBatch.Outcome].self, from: $0) }
                reply(outcomes ?? [], error)
            }
        }
        review.changed = { [weak self] in self?.updateMigrationControls() }
        credentials = review
        progress.step = .tools
    }

    private var pickerBoxes: [NSButton] = []
    private func finishWithoutMigration() {
        if !helperEnabled { progress.awaitingHelper = .init(names: [], cleanup: .keep) }
        withHelper { [weak self] in self?.advance() }
    }

    private func withHelper(_ action: @escaping () -> Void) {
        guard afterHelperSetup == nil else { return }
        if helperEnabled { progress.awaitingHelper = nil; action(); return }
        infoPopover.close()
        afterHelperSetup = action
        updateMigrationControls()
        enableHelper()
    }

    @objc private func goBack() {
        guard !migrating, afterHelperSetup == nil, let index = steps.firstIndex(of: progress.step), index > 0 else { return }
        guard credentials?.busy != true else { return }
        if showingResults {
            migrationPhase = .choosing
        } else {
            progress.step = steps[index - 1]
        }
        credentials = nil
        render(goingBack: true)
    }

    @objc private func finishCredentials() {
        guard progress.step == .tools, credentials?.busy != true else { return }
        credentials = nil
        progress.step = .homebrew
        render()
    }

    @objc private func goNext() {
        guard !migrating, !settingsBusy, window.attachedSheet == nil, !waitingForInstaller else { return }
        progress.choices = model.choices
        if progress.step == .paranoia {
            let preset = model.choices.preset
            for box in packageCheckboxes { box.state = preset.recommends(box.title) ? .on : .off }
            cleanupSelection = .uninstall
            savePreset()
            return
        }
        if progress.step == .tools {
            guard let credentials, !credentials.busy else { return }
            if credentials.selected.isEmpty { finishCredentials() } else { credentials.start() }
            return
        }
        if progress.step == .finish && !helperEnabled {
            withHelper {}
            return
        }
        if progress.step == .finish, case .offer(let edit) = model.shell {
            checkShell(edit)
            render()
            return
        }
        if progress.step == .homebrew && !showingResults {
            if canReviewMigration { chooseMigration() }
            else { finishWithoutMigration() }
        } else if progress.step == .homebrew {
            withHelper { [weak self] in self?.advance() }
        } else {
            advance()
        }
    }
    private func advance() {
        guard !migrating, let index = steps.firstIndex(of: progress.step) else { return }
        if index == steps.count - 1 { dismissSetup() }
        else { progress.step = steps[index + 1]; render() }
    }
    @objc private func dismissSetup() {
        guard !migrating, afterHelperSetup == nil, credentials?.busy != true else { return }
        shellTask?.cancel()
        progress.dismiss(); window.sheetParent?.endSheet(window); finished()
    }
    @objc private func togglePackageSelection() {
        let state: NSControl.StateValue = pickerBoxes.allSatisfy { $0.state == .on } ? .off : .on
        for checkbox in pickerBoxes { checkbox.state = state }
        updateMigrationControls()
    }
    private var waitingForInstaller: Bool {
        (progress.step == .homebrew || progress.step == .finish) && (helperBusy || helperChecking || afterHelperSetup != nil)
    }

    @objc private func updateMigrationControls() {
        back.isEnabled = !migrating && progress.step != .welcome && afterHelperSetup == nil
        closeButton.isEnabled = !migrating && afterHelperSetup == nil
        next.isHidden = false
        model.busy = settingsBusy || waitingForInstaller
        let selected = pickerBoxes.filter { $0.state == .on }.count
        pickerAction?.isEnabled = selected > 0
        if let action = pickerAction {
            action.title = selected == 1 ? "Migrate 1 Package" : "Migrate \(selected) Packages"
        }
        selectPackages.title = selected == pickerBoxes.count ? "Deselect All" : "Select All"
        skip.title = "Skip"
        skip.isHidden = true
        manualInfo.isHidden = true
        let title: String
        switch progress.step {
        case .welcome: title = "Next"
        case .paranoia: title = settingsBusy ? "Saving…" : "Save & Continue"
        case .homebrew where waitingForInstaller, .finish where waitingForInstaller: title = helperBusy ? "Enabling…" : "Checking…"
        case .homebrew where migrating: title = "Migrating…"
        case .homebrew where showingResults: title = "Continue"
        case .homebrew:
            title = canReviewMigration ? "Review Migration…" : "Continue"
            skip.action = #selector(skipMigration)
            skip.isHidden = !canReviewMigration
            manualInfo.isHidden = canReviewMigration || discovery.notes.isEmpty
        case .tools:
            guard let credentials else { return }
            skip.action = #selector(finishCredentials)
            skip.isHidden = credentials.busy || credentials.selected.isEmpty
            if credentials.busy { title = "Migrating…" }
            else if credentials.selected.isEmpty { title = "Continue" }
            else if credentials.stopped {
                skip.title = "Skip Remaining"
                title = credentials.retrying ? "Retry & Resume" : "Resume Import"
            } else { title = credentials.removeOriginals ? "Migrate Credentials" : "Import Credentials" }
        case .finish where !helperEnabled: title = "Enable Helper…"
        case .finish where model.shell == .updating: title = "Updating…"
        case .finish:
            if case .offer(let edit) = model.shell {
                title = "Update " + (edit.path as NSString).lastPathComponent
                skip.action = #selector(skipShellEdit)
                skip.isHidden = false
            } else { title = "Finish" }
        }
        if next.title != title { next.title = title }
        next.isEnabled = !migrating && !settingsBusy && !waitingForInstaller
        skip.isEnabled = !waitingForInstaller
        if progress.step == .tools, let credentials {
            next.keyEquivalent = credentials.busy ? "" : "\r"
            next.imagePosition = credentials.busy ? .noImage : .imageTrailing
        }
        if model.shell == .checking || model.shell == .updating { next.isEnabled = false; back.isEnabled = false }
        if settingsBusy || credentials?.busy == true { back.isEnabled = false; closeButton.isEnabled = false; next.isEnabled = false }
    }
    private func settingsFailed(_ message: String) {
        settingsBusy = false; updateMigrationControls()
        Self.showError(message, in: window)
    }
    private func savePreset() {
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
                var draft = self.model.choices.settings
                draft.revision = current.revision
                let approvalRevision = self.model.touchIDAvailable ? revision : nil
                self.saveSettings(draft, requireTouchID: self.model.touchIDAvailable && self.model.choices.touchID,
                                  approvalRevision: approvalRevision)
            }
        }
    }
    private func saveSettings(_ settings: KeychainDefaults, requireTouchID: Bool, approvalRevision: String?) {
        guard let peer = peer(), let data = try? JSONEncoder().encode(settings) else {
            settingsFailed("Reconnect to the helper to save your settings."); return
        }
        settingsBusy = true; updateMigrationControls()
        let id = settingsRequest
        peer.setKeychainDefaults(data, requireTouchID: requireTouchID, approvalRevision: approvalRevision) { [weak self] error in
            Task { @MainActor in
                guard let self, self.settingsRequest == id else { return }
                if let error { self.settingsFailed(error); return }
                self.model.choices.settings = settings
                self.currentTouchID = requireTouchID
                self.model.choices.touchID = requireTouchID
                self.progress.choices = self.model.choices
                self.settingsBusy = false
                self.advance()
            }
        }
    }
    private func makePackageInfo() -> NSButton {
        let title = "Manual migration details"
        let button = NSButton(image: NSImage(systemSymbolName: "info.circle", accessibilityDescription: title)!,
                              target: self, action: #selector(showManualMigrationDetails))
        button.isBordered = false
        button.controlSize = .small
        button.toolTip = title
        button.setAccessibilityLabel(title)
        return button
    }

    @objc private func showManualMigrationDetails(_ packageInfo: NSButton) {
        if infoPopover.isShown { infoPopover.close(); return }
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
        infoPopover.contentViewController = controller
        infoPopover.show(relativeTo: packageInfo.bounds, of: packageInfo, preferredEdge: .maxY)
    }
    func beginMigrationProgress(count: Int, credentialToolsOnly: Bool = false) {
        migrationPhase = .migrating; migrationID = UUID()
        migrationProgress.begin(count: count, credentialToolsOnly: credentialToolsOnly)
        render()
    }
    func reportMigrationProgress(_ message: String) {
        guard migrating else { return }
        migrationProgress.report(message)
    }
    @concurrent private static func moveHomebrewToTrash(_ inode: UInt64, reviewed: OnboardingDiscovery) async throws -> Bool {
        let current = OnboardingDiscovery.scan(paths: [])
        guard reviewed.coversTrashReview(current), current.homebrewInode == inode else {
            throw InstallError.message("Homebrew changed during migration. Review it again before moving it to the Trash.")
        }
        try await LifecycleConnection.trashHomebrew(inode)
        return true
    }

    private func confirmHomebrewTrash() async -> Bool {
        guard let warning = discovery.trashWarning(migrated: migratedPackages, loginShell: shell?.executable) else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Move Homebrew to the Trash anyway?"
        alert.informativeText = warning
        alert.addButton(withTitle: "Keep Homebrew").keyEquivalent = "\r"
        let move = alert.addButton(withTitle: "Move to Trash")
        move.hasDestructiveAction = true
        move.keyEquivalent = ""
        return await alert.beginSheetModal(for: window) == .alertSecondButtonReturn
    }

    private func migratePackages(_ names: [String], hardenedToolsOnly: Bool, cleanup: MigrationCleanup) {
        guard !names.isEmpty else { return }
        beginMigrationProgress(count: names.count, credentialToolsOnly: hardenedToolsOnly)
        let id = migrationID
        install(names.map(MigrationCheck.storeName).joined(separator: "\n")) { [weak self] result, failure in
            Task { @MainActor in
                guard let self, self.migrationID == id else { return }
                self.migrationID = UUID()
                let completed = Set(result?.components(separatedBy: "\n") ?? [])
                let installed = Set(names.filter { completed.contains(MigrationCheck.storeName($0)) })
                let failures = failure.flatMap { MigrationCheck.preparationFailures($0, requested: names[...]) }
                guard !installed.isEmpty else {
                    if let failures { self.reviewMigrationFailures(failures) }
                    else { self.migrationFailed(failure ?? "Installation did not complete.") }
                    return
                }
                for name in names {
                    self.migrationFailures[name] = installed.contains(name) ? nil :
                        failures?[name] ?? MigrationCheck.reason(for: name, failure: failure)
                }
                await self.finishMigration(installed, cleanup: cleanup,
                                           failed: failure != nil || installed.count != names.count)
            }
        }
    }

    private func finishMigration(_ installed: Set<String>, cleanup: MigrationCleanup, failed: Bool) async {
        migrationID = UUID()
        let id = migrationID
        migratedPackages.formUnion(installed)
        if !installed.isEmpty, cleanup == .uninstall {
            reportMigrationProgress("Uninstalling migrated packages with Homebrew…")
            let report = await uninstallHomebrew(discovery, installed) { [weak self] message in
                Task { @MainActor in
                    guard let self, self.migrationID == id, self.migrating else { return }
                    self.reportMigrationProgress(message)
                }
            }
            guard migrationID == id else { return }
            cleanupNotes += report.notes
            removedPackages.formUnion(report.removed)
            uninstallFailed = uninstallFailed || report.failed
        }
        if cleanup == .trash, let inode = discovery.homebrewInode {
            if !failed, !uninstallFailed, await confirmHomebrewTrash() {
                guard migrationID == id else { return }
                reportMigrationProgress("Moving Homebrew to the Trash…")
                do {
                    homebrewTrashed = try await trashHomebrew(inode, discovery)
                    if !homebrewTrashed { cleanupNotes.append("Homebrew stayed in place.") }
                } catch { cleanupNotes.append("Homebrew cleanup failed: " + error.localizedDescription) }
                guard migrationID == id else { return }
            } else {
                guard migrationID == id else { return }
                cleanupNotes.append("Homebrew stayed in place.")
            }
        }
        if !homebrewTrashed, cleanup != .uninstall,
           installed.contains(ManagedPackage.gcloud.packageName), discovery.includesGoogleCloud {
            cleanupNotes.append("Homebrew kept the Google Cloud cask because uninstall was off.")
        }
        packageCheckboxes.removeAll { installed.contains($0.title) }
        migrationPhase = .results
        migrationProgress.stop()
        reviewCredentials(installed)
        render()
    }

    func reviewMigrationFailures(_ failures: [String: String]) {
        migrationPhase = .choosing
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
            self.model.excluded.formUnion(self.remainingPackages.filter { failures[$0] != nil })
            self.render()
        }
    }
}

@MainActor private final class OnboardingDocument: NSView {
    override var isFlipped: Bool { true }
}
