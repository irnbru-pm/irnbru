import AppKit
import IrnBruCore
import IrnBruInstallation

struct OnboardingProgress {
    enum Step: String, CaseIterable {
        case welcome, helper, keychain, ecosystems, homebrew, tools, finish
        var title: String {
            switch self {
            case .welcome: "Welcome to IrnBru"
            case .helper: "A little help behind the scenes"
            case .keychain: "Your secrets, your settings"
            case .ecosystems: "Choose who manages your tools"
            case .homebrew: "Bring your Homebrew packages"
            case .tools: "Bring your command-line accounts"
            case .finish: "Make yourself at home"
            }
        }
    }
    let defaults: UserDefaults
    var shouldPresent: Bool { !defaults.bool(forKey: "onboardingDismissed") }
    var step: Step {
        get { Step(rawValue: defaults.string(forKey: "onboardingStep") ?? "") ?? .welcome }
        nonmutating set { defaults.set(newValue.rawValue, forKey: "onboardingStep") }
    }
    func dismiss() { defaults.set(true, forKey: "onboardingDismissed") }
    static func steps(hasTools: Bool) -> [Step] { Step.allCases.filter { hasTools || $0 != .tools } }
}

struct OnboardingDiscovery {
    let tools: [String]
    let formulae: [String]
    let notes: [String]

    static func scan(prefixes: [String] = ["/opt/homebrew", "/usr/local"],
                     paths: [String] = (ProcessInfo.processInfo.environment["PATH"] ?? "").components(separatedBy: ":") + ["/opt/homebrew/bin", "/usr/local/bin", "/opt/bru/bin"]) -> Self {
        let fm = FileManager.default
        let tools = ["gh", "aws"].filter { tool in
            paths.filter { $0.hasPrefix("/") }.contains { fm.isExecutableFile(atPath: $0 + "/" + tool) }
        }
        var formulae = Set<String>(), notes: [String] = []
        for prefix in prefixes {
            let cellar = URL(fileURLWithPath: prefix).appendingPathComponent("Cellar")
            guard fm.fileExists(atPath: cellar.path) else { continue }
            do {
                for name in try fm.contentsOfDirectory(atPath: cellar.path).sorted() {
                    guard BottlePlan.validName(name), !["gh", "awscli", "aws-cli"].contains(name) else { continue }
                    let directory = cellar.appendingPathComponent(name)
                    let versions = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                    // Only core receipts can safely map a local name to the core installer.
                    let core = versions.contains { version in
                        guard let data = try? Data(contentsOf: version.appendingPathComponent("INSTALL_RECEIPT.json")),
                              let receipt = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                              let source = receipt["source"] as? [String: Any] else { return false }
                        return source["tap"] as? String == "homebrew/core"
                    }
                    if core { formulae.insert(name) }
                    else { notes.append("\(name): custom tap or unreadable receipt; migrate manually.") }
                }
            } catch { notes.append("Could not read \(cellar.path): \(error.localizedDescription)") }
        }
        return Self(tools: tools, formulae: formulae.sorted(), notes: notes)
    }
}

@MainActor final class Onboarding: NSObject {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 740, height: 660), styleMask: [.titled], backing: .buffered, defer: false)
    private let progress: OnboardingProgress
    private let discovery: OnboardingDiscovery
    private let peer: () -> EngineService?
    private let enableHelper: () -> Void
    private let reconnect: () -> Void
    private let finished: () -> Void
    private let content = NSStackView()
    private let heading = NSTextField(labelWithString: "")
    private let counter = NSTextField(labelWithString: "")
    private let back = NSButton(title: "Back", target: nil, action: nil)
    private let next = NSButton(title: "Continue", target: nil, action: nil)
    private let dismissButton = NSButton(title: "Dismiss Setup", target: nil, action: nil)
    private let helperStatus = NSTextField(wrappingLabelWithString: "Connecting to the menu helper…")
    private let ecosystem = NSButton(checkboxWithTitle: "Delegate to ecosystem package managers where supported", target: nil, action: nil)
    private let migrationStatus = NSTextField(wrappingLabelWithString: "")
    private let migrate = NSButton(title: "Migrate Selected Packages…", target: nil, action: nil)
    private var choices: [NSButton] = []
    private var migrating = false
    private var migrationID = UUID()
    private var steps: [OnboardingProgress.Step] { OnboardingProgress.steps(hasTools: !discovery.tools.isEmpty) }
    private let keychain: KeychainSettingsView
    private let github: PackageInstallView
    private let aws: UpdateView
    private let credentials: AWSCredentialView

    init(peer: @escaping () -> EngineService?, enableHelper: @escaping () -> Void,
         reconnect: @escaping () -> Void = {}, defaults: UserDefaults = .standard, discovery: OnboardingDiscovery = .scan(), finished: @escaping () -> Void) {
        self.peer = peer; self.enableHelper = enableHelper; self.reconnect = reconnect; self.finished = finished
        progress = OnboardingProgress(defaults: defaults); self.discovery = discovery
        keychain = KeychainSettingsView(peer: peer)
        github = PackageInstallView(package: .gh, peer: peer, enableInstaller: enableHelper)
        aws = UpdateView(tool: "aws", peer: peer)
        credentials = AWSCredentialView(peer: peer)
        super.init()
        window.title = "Set up IrnBru"; window.isReleasedWhenClosed = false
        window.autorecalculatesKeyViewLoop = true
        let root = NSView(); window.contentView = root
        let scroll = NSScrollView(); scroll.hasVerticalScroller = true; scroll.drawsBackground = false
        content.orientation = .vertical; content.alignment = .leading; content.spacing = 18
        let document = OnboardingDocument()
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        document.addSubview(content)
        heading.font = .systemFont(ofSize: 27, weight: .semibold)
        counter.font = .systemFont(ofSize: 12, weight: .medium); counter.textColor = .secondaryLabelColor
        back.target = self; back.action = #selector(goBack)
        next.target = self; next.action = #selector(goNext); next.keyEquivalent = "\r"
        dismissButton.target = self; dismissButton.action = #selector(dismissSetup)
        ecosystem.state = defaults.bool(forKey: "preferEcosystemPackageManagers") ? .on : .off
        ecosystem.target = self; ecosystem.action = #selector(changeEcosystem)
        migrate.target = self; migrate.action = #selector(migratePackages)
        choices = discovery.formulae.map { name in
            let button = NSButton(checkboxWithTitle: name, target: nil, action: nil)
            button.state = .off
            return button
        }
        let footer = NSStackView(views: [dismissButton, NSView(), back, next]); footer.spacing = 12
        for view in [counter, heading, scroll, footer] { view.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(view) }
        content.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            counter.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 36), counter.topAnchor.constraint(equalTo: root.topAnchor, constant: 24),
            heading.leadingAnchor.constraint(equalTo: counter.leadingAnchor), heading.topAnchor.constraint(equalTo: counter.bottomAnchor, constant: 12),
            heading.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -36),
            scroll.leadingAnchor.constraint(equalTo: heading.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -36),
            scroll.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 24), scroll.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -24),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            content.leadingAnchor.constraint(equalTo: document.leadingAnchor), content.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            content.topAnchor.constraint(equalTo: document.topAnchor), content.bottomAnchor.constraint(equalTo: document.bottomAnchor),
            footer.leadingAnchor.constraint(equalTo: heading.leadingAnchor), footer.trailingAnchor.constraint(equalTo: scroll.trailingAnchor), footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -24)
        ])
        if !steps.contains(progress.step) { progress.step = .finish }
        render()
    }

    func connected() { keychain.refresh(); github.refresh(); aws.refresh(); credentials.refresh() }
    func disconnected() {
        keychain.invalidate(); github.invalidate(); aws.invalidate(); credentials.invalidate()
        if migrating { migrationID = UUID(); migrating = false; migrationStatus.stringValue = "Connection lost. An approved installation may have completed. Check Packages before retrying."; setMigrationControls() }
    }
    func updateHelperStatus(_ message: String) { helperStatus.stringValue = message }

    private func add(_ view: NSView) {
        content.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
    }
    private func note(_ text: String) {
        let label = NSTextField(wrappingLabelWithString: text); label.textColor = .secondaryLabelColor
        add(label)
    }
    private func render() {
        for view in content.arrangedSubviews { content.removeArrangedSubview(view); view.removeFromSuperview() }
        let step = progress.step
        heading.stringValue = step.title
        counter.stringValue = "SET UP IRNBRU  ·  \((steps.firstIndex(of: step) ?? 0) + 1) OF \(steps.count)"
        back.isEnabled = step != .welcome
        next.title = step == .finish ? "Finish" : "Continue"
        switch step {
        case .welcome:
            add(OnboardingArt())
            note("A comfortable home for your command-line tools. Install packages with care, keep credentials in Keychain, and decide which tools can use them.")
            note("We’ll walk through a few choices. Changes are saved as you go; you can skip optional migrations and revisit settings later. Quit midway and setup will return here next time.")
        case .helper:
            note("The menu helper handles requests and credential approvals. Enable the privileged installer to install protected packages. macOS may ask you to approve it in System Settings.")
            add(helperStatus)
            let button = NSButton(title: InstallerRegistration.currentActionTitle, target: self, action: #selector(enable))
            add(button)
            let reconnect = NSButton(title: "Reconnect / Refresh Status", target: self, action: #selector(refreshHelper)); add(reconnect)
        case .keychain:
            note("Choose the defaults for new secrets before importing accounts. Turn off access while locked to require this Mac to be unlocked whenever a secret is used.")
            add(keychain.view); keychain.refresh()
        case .ecosystems:
            add(ecosystem)
            note("Use rustup for Rust toolchains, uv for Python versions, and npm for Node packages where supported.")
            note("Coming soon: this preference is saved, but delegation has no effect yet. Leave it off to keep using IrnBru’s package sources.")
        case .homebrew:
            note("Install selected Homebrew core formulae under /opt/bru using IrnBru’s reviewed installation flow. Each package requires approval. Original Homebrew packages and configuration stay in place; versions may differ. Casks and custom taps are not imported.")
            if choices.isEmpty { note("No supported Homebrew core packages found in /opt/homebrew or /usr/local.") }
            for choice in choices { add(choice) }
            for message in discovery.notes { note(message) }
            if !choices.isEmpty { add(migrate) }
            add(migrationStatus)
        case .tools:
            note("Install the protected CLI integrations, then bring your accounts. Existing installations and credential files remain unchanged.")
            if discovery.tools.contains("gh") {
                add(github.view); github.refresh()
                note("GitHub: sign in to move account access to IrnBru’s Keychain custody. Run this in Terminal after installation:\n/opt/bru/bin/gh auth login")
            }
            if discovery.tools.contains("aws") {
                add(aws.view); aws.refresh(); add(credentials.view); credentials.refresh()
            }
        case .finish:
            add(OnboardingArt())
            note("You’re ready to explore. Find packages in the sidebar, and adjust credential access and Keychain defaults in Settings.")
            note("For migrated tools, use /opt/bru/bin or put it before Homebrew in your shell’s PATH. Check your tools before removing any original installations or plaintext credentials. Skipped setup can be revisited from Help → Set Up IrnBru.")
        }
        window.recalculateKeyViewLoop()
        window.makeFirstResponder(next)
    }
    @objc private func changeEcosystem() { progress.defaults.set(ecosystem.state == .on, forKey: "preferEcosystemPackageManagers") }
    @objc private func enable() { enableHelper() }
    @objc private func refreshHelper() {
        helperStatus.stringValue = InstallerRegistration.currentActionTitle
        reconnect()
        connected()
    }
    @objc private func goBack() {
        guard !migrating, let index = steps.firstIndex(of: progress.step), index > 0 else { return }
        progress.step = steps[index - 1]; render()
    }
    @objc private func goNext() {
        guard !migrating, let index = steps.firstIndex(of: progress.step) else { return }
        if index == steps.count - 1 { dismissSetup() }
        else { progress.step = steps[index + 1]; render() }
    }
    @objc private func dismissSetup() {
        guard !migrating else { return }
        progress.dismiss(); window.sheetParent?.endSheet(window); finished()
    }
    private func setMigrationControls() {
        back.isEnabled = !migrating; next.isEnabled = !migrating; dismissButton.isEnabled = !migrating; migrate.isEnabled = !migrating
        for choice in choices { choice.isEnabled = !migrating }
    }
    @objc private func migratePackages() {
        let selected = choices.filter { $0.state == .on }.map(\.title)
        guard !migrating, !selected.isEmpty else { migrationStatus.stringValue = "Choose at least one package."; return }
        guard peer() != nil else { migrationStatus.stringValue = "Reconnect to the helper before migrating."; return }
        migrating = true; migrationID = UUID(); setMigrationControls()
        install(selected, id: migrationID)
    }
    private func install(_ names: [String], id: UUID) {
        guard let name = names.first else {
            migrating = false; migrationStatus.stringValue = "Selected packages migrated. Original Homebrew installations are unchanged."; setMigrationControls(); return
        }
        guard let peer = peer() else { disconnected(); return }
        migrationStatus.stringValue = "Preparing \(name) for approval…"
        peer.installBottle(name) { [weak self] result, failure in
            Task { @MainActor in
                guard let self, self.migrationID == id else { return }
                guard result != nil, failure == nil else {
                    self.migrating = false; self.migrationStatus.stringValue = failure ?? "Installation did not complete. Retry when ready."; self.setMigrationControls(); return
                }
                self.choices.first { $0.title == name }?.state = .off
                self.install(Array(names.dropFirst()), id: id)
            }
        }
    }
}

@MainActor private final class OnboardingDocument: NSView {
    override var isFlipped: Bool { true }
}

/// Small vector drawings stay crisp in either appearance, without bundled raster assets.
@MainActor private final class OnboardingArt: NSView {
    init() {
        super.init(frame: .zero)
        heightAnchor.constraint(equalToConstant: 170).isActive = true
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { nil }
    override func draw(_ dirtyRect: NSRect) {
        let origin = NSPoint(x: bounds.midX - 130, y: 18)
        NSColor.controlAccentColor.withAlphaComponent(0.8).setStroke()
        let path = NSBezierPath(); path.lineWidth = 2; path.lineCapStyle = .round; path.lineJoinStyle = .round
        func line(_ points: [(CGFloat, CGFloat)]) {
            guard let first = points.first else { return }
            path.move(to: NSPoint(x: origin.x + first.0, y: origin.y + first.1))
            for point in points.dropFirst() { path.line(to: NSPoint(x: origin.x + point.0, y: origin.y + point.1)) }
        }
        // An open parcel, a growing sprig, and a few stars.
        line([(50, 36), (120, 8), (190, 36), (190, 94), (120, 66), (50, 94), (50, 36)])
        line([(120, 8), (120, 66), (100, 96), (30, 124), (50, 94)])
        line([(120, 66), (145, 96), (215, 124), (190, 94)])
        line([(100, 96), (145, 114), (145, 96)])
        path.move(to: NSPoint(x: origin.x + 126, y: origin.y + 88))
        path.curve(to: NSPoint(x: origin.x + 126, y: origin.y + 146), controlPoint1: NSPoint(x: origin.x + 113, y: origin.y + 114), controlPoint2: NSPoint(x: origin.x + 146, y: origin.y + 127))
        line([(128, 121), (107, 137), (108, 121), (128, 121)])
        line([(131, 132), (154, 147), (150, 131), (131, 132)])
        for (x, y) in [(18.0, 65.0), (233.0, 78.0), (77.0, 145.0)] {
            line([(x - 5, y), (x + 5, y)]); line([(x, y - 5), (x, y + 5)])
        }
        path.stroke()
    }
}
