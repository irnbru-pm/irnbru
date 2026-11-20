import AppKit
import IrnBruCore
import IrnBruAuthorization
import IrnBruInstallation
import ServiceManagement

struct OnboardingProgress {
    enum Step: String, CaseIterable {
        case welcome, keychain, homebrew, tools, finish
        var title: String {
            switch self {
            case .welcome: "A New Kind of Package Manager"
            case .keychain: "Customize IrnBru"
            case .homebrew: "Migrate from Homebrew"
            case .tools: "Bring your Accounts"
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
    var indirectDependencyCount = 0
    var credentialFormulae: [String] = []

    static func scan(prefixes: [String] = ["/opt/homebrew", "/usr/local"],
                     paths: [String] = (ProcessInfo.processInfo.environment["PATH"] ?? "").components(separatedBy: ":") + ["/opt/homebrew/bin", "/usr/local/bin", "/opt/bru/bin"]) -> Self {
        let fm = FileManager.default
        let tools = ["gh", "aws"].filter { tool in
            paths.filter { $0.hasPrefix("/") }.contains { fm.isExecutableFile(atPath: $0 + "/" + tool) }
        }
        var formulae = Set<String>(), dependencies = Set<String>(), explicit = Set<String>(), notes: [String] = []
        var credentialFormulae = Set<String>()
        for prefix in prefixes {
            let cellar = URL(fileURLWithPath: prefix).appendingPathComponent("Cellar")
            guard fm.fileExists(atPath: cellar.path) else { continue }
            do {
                for name in try fm.contentsOfDirectory(atPath: cellar.path).sorted() {
                    guard BottlePlan.validName(name) else { continue }
                    let directory = cellar.appendingPathComponent(name)
                    let versions = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                    let receipts = versions.compactMap { version -> [String: Any]? in
                        guard let data = try? Data(contentsOf: version.appendingPathComponent("INSTALL_RECEIPT.json")) else { return nil }
                        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                    }
                    let requested = receipts.filter { $0["installed_on_request"] as? Bool == true }
                    if !requested.isEmpty {
                        explicit.insert(name)
                        // Only core receipts can safely map a local name to the core installer.
                        if requested.contains(where: { ($0["source"] as? [String: Any])?["tap"] as? String == "homebrew/core" }) {
                            if ["gh", "awscli", "aws-cli"].contains(name) { credentialFormulae.insert(name == "gh" ? "gh" : "awscli") }
                            else { formulae.insert(name) }
                        } else { notes.append("\(name): custom tap; migrate manually.") }
                    } else if receipts.contains(where: { $0["installed_as_dependency"] as? Bool == true }) {
                        dependencies.insert(name)
                    } else { notes.append("\(name): installation reason unavailable; review manually.") }
                }
            } catch { notes.append("Could not read \(cellar.path): \(error.localizedDescription)") }
        }
        return Self(tools: tools, formulae: formulae.sorted(), notes: notes, indirectDependencyCount: dependencies.subtracting(explicit).count, credentialFormulae: credentialFormulae.sorted())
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
    private let enableHelper: () -> Void
    private let finished: () -> Void
    private let content = NSStackView()
    private let heading = NSTextField(wrappingLabelWithString: "")
    private let scroll = NSScrollView()
    private var accountTools: [String] {
        progress.defaults.stringArray(forKey: "onboardingSelectedTools") ?? discovery.tools
    }
    private var movedCredentialTools = Set<String>()
    private var remainingCredentialTools: [String] { discovery.credentialFormulae.filter { !movedCredentialTools.contains($0) } }
    private var migratingCredentialTools = false
    private weak var pickerAction: NSButton?
    private let toolTabs = NSSegmentedControl()
    private let counter = NSTextField(labelWithString: "")
    private let back = NSButton(image: NSImage(systemSymbolName: "chevron.backward", accessibilityDescription: "Back")!, target: nil, action: nil)
    private let next = NSButton(title: "Continue", target: nil, action: nil)
    private let standardClose = NSWindow.standardWindowButton(.closeButton, for: [.titled, .closable])
    private lazy var closeButton = standardClose ?? NSButton(title: "Close", target: nil, action: nil)
    private var helperRegistrationStatus = SMAppService.daemon(plistName: "dev.mxcl.irnbru.bru-installer.plist").status
    private var helperEnabled: Bool { helperRegistrationStatus == .enabled }
    private var helperBusy = false
    private let helperStatus = NSTextField(wrappingLabelWithString: "Connecting to the menu helper…")
    private let configure = NSButton(title: "Configure…", target: nil, action: nil)
    private var settingsBusy = false
    private var settingsRequest = UUID()
    let migrationProgress = MigrationProgressView()
    private let selectPackages = NSButton(title: "", target: nil, action: nil)
    private let packageInfo = NSButton(image: NSImage(systemSymbolName: "info.circle", accessibilityDescription: "Manual migration details")!, target: nil, action: nil)
    private let packagePopover = NSPopover()
    private var packageCheckboxes: [NSButton] = []
    private var migrating = false
    private var migrationID = UUID()
    private var steps: [OnboardingProgress.Step] { OnboardingProgress.steps(hasTools: !accountTools.isEmpty) }
    private let github: PackageInstallView
    private let aws: UpdateView
    private let credentials: AWSCredentialView

    init(peer: @escaping () -> EngineService?, enableHelper: @escaping () -> Void,
         defaults: UserDefaults = .standard, discovery: OnboardingDiscovery = .scan(), finished: @escaping () -> Void) {
        self.peer = peer; self.enableHelper = enableHelper; self.finished = finished
        defaults.register(defaults: ["preferEcosystemPackageManagers": true])
        progress = OnboardingProgress(defaults: defaults); self.discovery = discovery
        github = PackageInstallView(package: .gh, compact: true, peer: peer, enableInstaller: enableHelper)
        aws = UpdateView(tool: "aws", compact: true, peer: peer)
        credentials = AWSCredentialView(compact: true, peer: peer)
        super.init()
        for field in [github.status, aws.status, credentials.status] {
            field.usesAlerts = true
        }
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
        toolTabs.target = self; toolTabs.action = #selector(changeTool)
        toolTabs.setAccessibilityLabel("Account to migrate")
        if !steps.contains(progress.step) { progress.step = .finish }
        render()
    }

    func connected() { github.refresh(); aws.refresh(); credentials.refresh() }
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
        github.invalidate(); aws.invalidate(); credentials.invalidate()
        updateHelperStatus("Helper disconnected.")
        if migrating {
            migrationFailed(migratingCredentialTools ? "Connection lost. Review the saved credentials before retrying." : "Connection lost. An approved installation may have completed. Check Packages before retrying.")
        } else {
            Self.showError(message, in: window)
        }
    }
    private func migrationFailed(_ message: String) {
        migrationID = UUID()
        migrating = false
        migrationProgress.stop()
        render()
        Self.showError(message, in: window)
    }
    func updateHelperStatus(_ message: String) {
        helperStatus.stringValue = message
        updateHelperControls(status: SMAppService.daemon(plistName: "dev.mxcl.irnbru.bru-installer.plist").status)
    }
    func setHelperBusy(_ busy: Bool) {
        helperBusy = busy
        updateHelperControls(status: SMAppService.daemon(plistName: "dev.mxcl.irnbru.bru-installer.plist").status)
    }
    func updateHelperControls(status: SMAppService.Status) {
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
        let label = NSTextField(wrappingLabelWithString: text); label.textColor = .secondaryLabelColor
        add(label)
    }
    private func migrationSection(_ title: String, _ views: [NSView]) -> NSStackView {
        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        let stack = NSStackView(views: [heading] + views)
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 10
        ToolNavigation.fitContents(stack)
        return stack
    }
    private func render() {
        packagePopover.close()
        for view in content.arrangedSubviews { content.removeArrangedSubview(view); view.removeFromSuperview() }
        let step = progress.step
        heading.stringValue = migrating && step == .homebrew ? "Migrating Packages" : step.title
        counter.stringValue = "ONBOARDING  ·  \((steps.firstIndex(of: step) ?? 0) + 1) OF \(steps.count)"
        updateMigrationControls()
        switch step {
        case .welcome:
            add(OnboardingArt(mural: true))
            note("IrnBru is a new kind of package manager for a new kind of user. Protected installs, Installation Control & Granular Execution Control.")
            note("To get started we need to first enable the IrnBru Privileged Helper.")
            add(helperStatus)
            helperStatus.isHidden = !helperBusy && helperRegistrationStatus != .requiresApproval
        case .keychain:
            for (title, description) in [
                ("Sync with iCloud Keychain", "Save credentials and tokens once and use them on your other Macs."),
                ("Allow access while locked", "After the first unlock, tools can keep using saved credentials when you lock your Mac."),
                ("Prefer vendor’d packages and ecosystem package managers", "When appropriate, prefer codesigned, vendor’d binaries & delegate to their ecosystem package managers.")
            ] {
                let title = NSTextField(wrappingLabelWithString: title)
                title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
                add(title)
                content.setCustomSpacing(4, after: title)
                note(description)
            }
        case .homebrew:
            if migrating {
                add(migrationProgress)
                break
            }
            migrationChoice("Migrate all Homebrew packages", "Install selected packages with IrnBru. Homebrew and its installed copies stay in place.", "Choose Packages…", #selector(choosePackages), available: !packageCheckboxes.isEmpty || !discovery.credentialFormulae.isEmpty)
            migrationChoice("Migrate credential tools and their credentials", "Use IrnBru’s credential and execution controls for selected tools. Keep using Homebrew for everything else.", "Choose Tools…", #selector(chooseCredentialTools), available: !remainingCredentialTools.isEmpty)
            migrationChoice("Skip migration", "Keep your current setup. You can return here from the Help menu.", "Skip", #selector(skipMigration), available: true)
        case .tools:
            toolTabs.segmentCount = accountTools.count
            for (index, tool) in accountTools.enumerated() { toolTabs.setLabel(tool == "gh" ? "GitHub CLI" : "AWS CLI", forSegment: index) }
            if !accountTools.indices.contains(toolTabs.selectedSegment) { toolTabs.selectedSegment = 0 }
            if accountTools.count > 1 { add(toolTabs) }
            let tool = accountTools[toolTabs.selectedSegment]
            if tool == "gh" {
                note("Install IrnBru’s GitHub CLI, then sign in to store your account in protected Keychain custody.")
                add(migrationSection("1. Install GitHub CLI", [github.view])); github.refresh()
                let command = NSTextField(labelWithString: "/opt/bru/bin/gh auth login")
                command.font = .monospacedSystemFont(ofSize: 13, weight: .medium)
                command.isSelectable = true
                let instruction = NSTextField(wrappingLabelWithString: "Run this in Terminal after installation:")
                instruction.textColor = .secondaryLabelColor
                add(migrationSection("2. Sign in", [instruction, command]))
                note("Your existing GitHub CLI installation stays in place.")
            } else {
                note("Install IrnBru’s AWS CLI, then choose a profile to copy into protected Keychain custody.")
                add(migrationSection("1. Install AWS CLI", [aws.view])); aws.refresh()
                add(migrationSection("2. Import a profile", [credentials.view])); credentials.refresh()
                note("Source credential files stay unchanged. Remove plaintext keys only after checking the imported account.")
            }
        case .finish:
            add(OnboardingArt())
            note("You’re ready to explore. Find packages in the sidebar, and adjust credential access and Keychain defaults in Settings.")
            if let commands = progress.defaults.stringArray(forKey: "onboardingProtectedCommands"), !commands.isEmpty {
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
        let label = NSTextField(wrappingLabelWithString: title)
        label.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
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
        progress.defaults.set([String](), forKey: "onboardingSelectedTools")
        progress.step = .finish; render()
    }
    @objc private func choosePackages() { chooseMigration(credentialToolsOnly: false) }
    @objc private func chooseCredentialTools() { chooseMigration(credentialToolsOnly: true) }

    private func chooseMigration(credentialToolsOnly: Bool) {
        guard !migrating, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = credentialToolsOnly ? "Choose packages to migrate & harden" : "Choose packages to migrate"
        alert.informativeText = credentialToolsOnly
            ? "Select packages to install immutably to `/opt/bru`. Credential migration happens in the next step."
            : "Select packages to install immutably to `/opt/bru`. Casks and custom taps require manual migration. Credential migration (if any) happens in the next step."
        let tools = (credentialToolsOnly ? remainingCredentialTools : discovery.credentialFormulae).map {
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
        alert.accessoryView = MigrationPackageTable(boxes: boxes, footer: footer)
        let action = alert.addButton(withTitle: credentialToolsOnly ? "Install Tools and Move Credentials" : "Migrate")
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
            let chosen = tools.filter { $0.state == .on }.map(\.title)
            if credentialToolsOnly { self.migrateCredentialTools(chosen); return }
            self.progress.defaults.removeObject(forKey: "onboardingProtectedCommands")
            self.progress.defaults.set(chosen.map { $0 == "awscli" ? "aws" : "gh" }, forKey: "onboardingSelectedTools")
            let packages = self.selectedPackages
            if packages.isEmpty { self.advance() } else { self.migratePackages(packages[...]) }
        }
    }
    private var pickerBoxes: [NSButton] = []
    private func migrateCredentialTools(_ tools: [String]) {
        guard !tools.isEmpty, let peer = peer() else { migrationFailed("Reconnect to the helper before moving credentials."); return }
        beginMigrationProgress(count: tools.count, credentialToolsOnly: true)
        let id = migrationID
        Task {
            for tool in tools {
                guard migrationID == id else { return }
                guard let package = ManagedPackage(installName: tool), let candidate = package.candidate else {
                    migrationFailed("Unsupported credential tool."); return
                }
                reportMigrationProgress("Checking the protected version of \(package.name)…")
                let (data, failure): (Data?, String?) = await withCheckedContinuation { continuation in
                    peer.packageInstallationState(package.rawValue) { continuation.resume(returning: ($0, $1)) }
                }
                guard migrationID == id else { return }
                guard failure == nil, let data, data.count <= 8192,
                      let state = try? JSONDecoder().decode(InstallationState.self, from: data),
                      state.candidate == candidate else {
                    migrationFailed(failure ?? "Could not verify the installer for \(package.name)."); return
                }
                if state.installed == nil {
                    reportMigrationProgress("Installing \(package.name)…")
                    let (result, error): (String?, String?) = await withCheckedContinuation { continuation in
                        peer.installPackage(package.rawValue, candidate: candidate.digest) { continuation.resume(returning: ($0, $1)) }
                    }
                    guard migrationID == id else { return }
                    guard result != nil, error == nil else {
                        migrationFailed(error ?? "Could not install \(package.name)."); return
                    }
                }
                reportMigrationProgress("Moving credentials for \(tool)…")
                let error: String? = await withCheckedContinuation { continuation in
                    peer.moveHomebrewCredentials(tool) { continuation.resume(returning: $0) }
                }
                guard migrationID == id else { return }
                if let error {
                    migrationFailed("\(package.name) is installed. Credential migration did not finish: \(error)")
                    return
                }
                movedCredentialTools.insert(tool)
                migrationProgress.completePackages(1)
            }
            progress.defaults.set(movedCredentialTools.sorted().compactMap { ManagedPackage(installName: $0)?.command }, forKey: "onboardingProtectedCommands")
            migrating = false; migrationProgress.stop(); skipMigration()
        }
    }
    @objc private func changeTool() { render() }
    static func helperConfirmation() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Enable the IrnBru helper?"
        alert.informativeText = "The helper runs in the background to handle credential approvals and install protected packages with administrator privileges. macOS may ask you to approve it in System Settings."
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
        guard !migrating, !helperBusy, !settingsBusy else { return }
        if progress.step == .keychain { chooseSettings(configuring: false); return }
        if progress.step == .welcome && !helperEnabled {
            guard window.attachedSheet == nil else { return }
            Self.helperConfirmation().beginSheetModal(for: window) { [weak self] response in
                guard response == .alertFirstButtonReturn, let self, !self.helperBusy else { return }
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
    private var selectedPackages: [String] {
        packageCheckboxes.filter { $0.state == .on }.map(\.title)
    }
    @objc private func togglePackageSelection() {
        let state: NSControl.StateValue = pickerBoxes.allSatisfy { $0.state == .on } ? .off : .on
        for checkbox in pickerBoxes { checkbox.state = state }
        updateMigrationControls()
    }
    @objc private func updateMigrationControls() {
        back.isEnabled = !migrating && progress.step != .welcome
        next.isEnabled = !migrating
        closeButton.isEnabled = !migrating
        next.isHidden = progress.step == .homebrew
        let selected = pickerBoxes.filter { $0.state == .on }.count
        pickerAction?.isEnabled = selected > 0
        if let action = pickerAction, action.title.hasPrefix("Migrate") {
            action.title = selected == 1 ? "Migrate 1 Package" : "Migrate \(selected) Packages"
        }
        selectPackages.title = selected == pickerBoxes.count ? "Deselect All" : "Select All"
        next.title = progress.step == .finish ? "Finish" : "Continue"
        if progress.step == .welcome {
            next.title = helperBusy ? "Enabling…" : helperEnabled ? "Continue" : "Enable Helper"
            next.isEnabled = !helperBusy
        }
        configure.isHidden = progress.step != .keychain
        configure.isEnabled = !settingsBusy
        if progress.step == .keychain { next.title = settingsBusy ? "Saving…" : "Use IrnBru Defaults" }
        if settingsBusy { next.isEnabled = false; back.isEnabled = false; closeButton.isEnabled = false }
        if migrating { next.title = "Migrating…" }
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
        peer.keychainDefaults { [weak self] data, error in
            Task { @MainActor in
                guard let self, self.settingsRequest == id else { return }
                guard let data, data.count <= 4096, let current = try? JSONDecoder().decode(KeychainDefaults.self, from: data) else {
                    self.settingsFailed(error ?? "Could not load Keychain settings."); return
                }
                if configuring {
                    self.settingsBusy = false; self.updateMigrationControls()
                    let choices = OnboardingSettingsView(current: current, delegate: self.progress.defaults.bool(forKey: "preferEcosystemPackageManagers"))
                    let alert = NSAlert()
                    alert.messageText = "Customize IrnBru"
                    alert.informativeText = "These are the core settings that control IrnBru’s credential vault and execution control engines."
                    alert.accessoryView = choices
                    alert.addButton(withTitle: "Save and Continue"); alert.addButton(withTitle: "Cancel")
                    alert.beginSheetModal(for: self.window) { [weak self] response in
                        guard let self, response == .alertFirstButtonReturn, self.settingsRequest == id else { return }
                        self.saveSettings(choices.configuration, delegate: choices.ecosystem.state == .on)
                    }
                } else {
                    self.saveSettings(KeychainDefaults(revision: current.revision), delegate: true)
                }
            }
        }
    }
    private func saveSettings(_ settings: KeychainDefaults, delegate: Bool) {
        guard let peer = peer(), let data = try? JSONEncoder().encode(settings) else {
            settingsFailed("Reconnect to the helper to save your settings."); return
        }
        settingsBusy = true; updateMigrationControls()
        let id = settingsRequest
        peer.setKeychainDefaults(data) { [weak self] error in
            Task { @MainActor in
                guard let self, self.settingsRequest == id else { return }
                if let error { self.settingsFailed(error); return }
                self.progress.defaults.set(delegate, forKey: "preferEcosystemPackageManagers")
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
        let configuration = "IrnBru bottles read system configuration from /etc. Compare your Homebrew configuration in /opt/homebrew/etc or /usr/local/etc with /opt/bru/opt/<package>/etc.example before copying settings into /etc."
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
        migratingCredentialTools = credentialToolsOnly
        migrating = true; migrationID = UUID()
        migrationProgress.begin(count: count, credentialToolsOnly: credentialToolsOnly)
        render()
    }
    func reportMigrationProgress(_ message: String) {
        guard migrating else { return }
        migrationProgress.report(message)
    }
    private func migratePackages(_ packages: ArraySlice<String>) {
        packagePopover.close()
        scroll.contentView.scroll(to: .zero)
        if peer() == nil {
            migrationFailed("Reconnect to the helper before migrating.")
            return
        }
        beginMigrationProgress(count: packages.count)
        let id = migrationID
        Task {
            var remaining = packages
            var failures: [String: String] = [:]
            do {
                while !remaining.isEmpty {
                    let batch = remaining.prefix(32)
                    let rejected = try await MigrationCheck.failures(for: Array(batch))
                    guard migrationID == id else { return }
                    failures.merge(rejected) { first, _ in first }
                    remaining = remaining.dropFirst(batch.count)
                }
                if failures.isEmpty { install(packages, id: id) }
                else { reviewMigrationFailures(failures) }
            } catch {
                guard migrationID == id else { return }
                migrationFailed(error.localizedDescription)
            }
        }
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
        details.string = failures.sorted { $0.key < $1.key }.map { "\($0.key) — \($0.value)" }.joined(separator: "\n\n")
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
    private func install(_ names: ArraySlice<String>, id: UUID, batchSize: Int = 32) {
        guard let first = names.first else {
            migrating = false; migrationProgress.stop(); advance(); return
        }
        guard let peer = peer() else { migrationFailed("Reconnect to the helper before migrating."); return }
        let batch = names.prefix(batchSize)
        let subject = batch.count == 1 ? first : "\(batch.count) packages"
        reportMigrationProgress("Preparing \(subject) for approval…")
        peer.installBottle(batch.joined(separator: "\n")) { [weak self] result, failure in
            Task { @MainActor in
                guard let self, self.migrationID == id else { return }
                guard result != nil, failure == nil else {
                    if failure == BottlePlan.publicPathLimitMessage {
                        if batch.count > 1 {
                            self.reportMigrationProgress("This group has too many public paths. Retrying in smaller groups…")
                            self.install(names, id: id, batchSize: batch.count / 2)
                        } else {
                            self.reviewMigrationFailures([first: "This package and its dependencies exceed the installer’s public path limit."])
                        }
                    } else if let failure, let report = MigrationCheck.preparationFailures(failure, requested: batch) {
                        self.reviewMigrationFailures(report)
                    } else {
                        self.migrationFailed(failure ?? "Installation did not complete. Retry when ready.")
                    }
                    return
                }
                self.migrationProgress.completePackages(batch.count)
                for checkbox in self.packageCheckboxes where batch.contains(checkbox.title) {
                    checkbox.removeFromSuperview()
                }
                self.packageCheckboxes.removeAll { batch.contains($0.title) }
                self.updateMigrationControls()
                self.install(names.dropFirst(batch.count), id: id, batchSize: batchSize)
            }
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
