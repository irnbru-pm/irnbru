import AppKit
import AppUpdater
import IrnBruInstallation
import IrnBruCore
import IrnBruAuthorization
import OSLog
import Security

@MainActor final class HelperDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var countItems: [NSMenuItem] = []
    private var statusItem: NSStatusItem!
    private var listener: NSXPCListener!
    private var server: Server!
    private var packages: PackageServer?
    private var activeWindows: [GrantSummary] = []
    private var windowItems: [UUID: NSMenuItem] = [:]
    private var endWindow: (UUID) -> Void = { _ in }
    private var nextFlashFace = IconFace.top
    private var restoreIcon: DispatchWorkItem?
    private var cloudServices: [OAuthService] = []
    private var fly: OAuthService?
    private var cf: OAuthService?
    private var gcloud: OAuthService?
    private var github: GitHubService?
    private var aws: AWSService?
    private var gpg: GPGService?
    private var ssh: SSHService?
    private var appURL: URL!
    private var terminationSignal: DispatchSourceSignal?
    private var quitting = false
    private var confirmingQuit = false
    private var quitInterruptions: () -> [String] = { [] }
    private let log = Logger(subsystem: Identity.helper, category: "lifecycle")

    func applicationDidFinishLaunching(_ notification: Notification) {
        appURL = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        guard Bundle(url: appURL)?.bundleIdentifier == Identity.app else {
            log.error("Helper must run inside the IrnBru application bundle")
            NSApp.terminate(nil)
            return
        }
        let agent = LaunchAgent(appURL: appURL)
        do { try agent.reconcileLogin(installerVerified: false) }
        catch { log.error("Could not configure login startup: \(error.localizedDescription)") }
        let approvals = ToolApprovals()
        BlessingService.shared.openConfiguration = { [weak self] path in
            self?.server.showTool("script:" + path)
            self?.openApp()
        }
        let awsApprovals = ToolApprovals(tool: .aws)
        let gcloudApprovals = ToolApprovals(tool: .gcloud)
        let cloud = CredentialTool.allCases.filter { $0.usesCloudSession || $0 == .keyring }.map { ToolApprovals(tool: $0) }
        let flyApprovals = ToolApprovals(tool: .fly)
        let cfApprovals = ToolApprovals(tool: .cf)
        for gate in [awsApprovals, gcloudApprovals, cfApprovals, flyApprovals] + cloud {
            gate.machineAuthentication = { try await approvals.authenticate(in: $0, action: $1) }
            gate.machineRevision = { approvals.currentRevision }
            gate.machineTouchID = { approvals.requiresTouchID }
        }
        let ssh = SSHService(authentication: approvals)
        self.ssh = ssh
        let gpg = GPGService(authentication: approvals, appURL: appURL)
        self.gpg = gpg
        aws = AWSService(approvals: awsApprovals)
        gcloud = OAuthService(gcloudApprovals, package: .gcloud)
        cloudServices = cloud.compactMap { gate in SignedCLIPackage(rawValue: gate.tool.rawValue).map { OAuthService(gate, package: $0) } }
        fly = OAuthService(flyApprovals, package: .fly)
        cf = OAuthService(cfApprovals, package: .cf)
        github = GitHubService(approvals: approvals)
        var credentialServiceStarted = false
        do { try BlessingService.shared.start(authentication: approvals); try github?.start(); try aws?.start(); try gpg.start(); try gcloud?.start(); try cf?.start(); try fly?.start(); for service in cloudServices { try service.start() }; credentialServiceStarted = true }
        catch { log.error("Credential service unavailable: \(error.localizedDescription)") }
        let engine = Engine(loginEnabled: { agent.loginEnabled }, credentialOperationsAvailable: credentialServiceStarted && approvals.isAvailable) { enabled in
            try agent.setLoginEnabled(enabled)
            UserDefaults.standard.set(enabled, forKey: "startAtLogin")
        }
        server = Server(engine: engine, approvals: approvals, awsApprovals: awsApprovals, gcloudApprovals: gcloudApprovals, cfApprovals: cfApprovals, flyApprovals: flyApprovals, cloudGates: Dictionary(uniqueKeysWithValues: cloud.map { ($0.tool.rawValue, $0) }), ssh: ssh, gpg: gpg)
        packages = PackageServer(server: server)
        Task { await ReviewedCatalogCache.shared.maintain() }
        let updates = server.updates
        PackageSnapshotCache.shared.start { key, background in
            switch key {
            case "inventory":
                let client = BottleInstallationClient(); defer { client.close() }
                return try await client.inventory()
            case "updates": return try await HomebrewUpdates.check(background: background)
            default: return try await updates.snapshot(tool: key, installedOnly: true)
            }
        }
        listener = NSXPCListener(machServiceName: Identity.service)
        listener.delegate = server
        listener.resume()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let statusImage = Bundle.main.url(forResource: "NSMenuItem", withExtension: "png")
            .flatMap(NSImage.init(contentsOf:)) ?? NSImage(systemSymbolName: "shield.fill", accessibilityDescription: "IrnBru")
        // Loading a PNG by URL does not discover its sibling @2x representation.
        if let retinaURL = Bundle.main.url(forResource: "NSMenuItem@2x", withExtension: "png"),
           let retinaData = try? Data(contentsOf: retinaURL),
           let retina = NSBitmapImageRep(data: retinaData) {
            retina.size = NSSize(width: 18, height: 18)
            statusImage?.addRepresentation(retina)
        }
        statusImage?.size = NSSize(width: 18, height: 18)
        statusImage?.isTemplate = true
        statusItem.button?.image = statusImage
        statusItem.button?.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .light)
        ApprovalCounts.shared.didAutoApprove = { [weak self] in
            guard AppPreferences.flashAutomaticApprovals, let statusImage else { return }
            self?.flashIcon(statusImage)
        }
        let gates = [approvals, awsApprovals, gcloudApprovals, cfApprovals, flyApprovals, gpg.approvals] + cloud
        var grantsByTool: [String: [IrnBruAuthorization.ActiveGrant]] = [:]
        let observe: (ToolApprovals) -> Void = { [weak self] gate in
            let tool = gate.gateID
            gate.openDetails = { [weak self] id in
                self?.server.showTool(tool, requestID: id.uuidString)
                self?.openApp()
            }
            gate.grantsChanged = { [weak self] grants in
                guard grants != grantsByTool[tool, default: []] else { return }
                grantsByTool[tool] = grants
                let active = grantsByTool.keys.sorted().flatMap { grantsByTool[$0] ?? [] }
                self?.activeWindows = active.summaries()
                self?.statusItem.button?.title = active.isEmpty ? "" : " \(active.count)"
                self?.statusItem.button?.setAccessibilityLabel(active.isEmpty ? "IrnBru" : "IrnBru, \(active.count) open approval windows")
                self?.updateWindowItems()
            }
        }
        quitInterruptions = {
            let requests = (gates + Array(ssh.gates.values)).flatMap(\.quitInterruptions)
            return requests + CallerReview.pendingNames + BlessingService.shared.runningScriptNames
                + (ssh.isRunning ? ["SSH agent"] : [])
        }
        ssh.gateCreated = observe
        (gates + Array(ssh.gates.values)).forEach(observe)
        endWindow = { id in
            if let gate = (gates + Array(ssh.gates.values)).first(where: { grantsByTool[$0.gateID]?.contains(where: { $0.id == id }) == true }) {
                try? gate.controlTemporary(id, action: "end")
            }
        }
        statusItem.button?.setAccessibilityLabel("IrnBru")
        let menu = NSMenu()
        menu.delegate = self
        countItems = ApprovalCounts.shared.rows.map { row in
            let item = menu.addItem(withTitle: "\(row.label) \(row.count)", action: nil, keyEquivalent: "")
            item.view = ApprovalCountView(label: row.label, count: row.count)
            item.isEnabled = false
            return item
        }
        menu.addItem(.separator())
        let open = menu.addItem(withTitle: "Open IrnBru", action: #selector(openApp), keyEquivalent: "")
        open.target = self
        menu.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "").target = self
        let updateDivider = NSMenuItem.separator()
        let update = NSMenuItem(title: "Update IrnBru", action: #selector(checkForUpdates), keyEquivalent: "")
        update.target = self
        updateDivider.isHidden = true
        update.isHidden = true
        menu.addItem(updateDivider)
        menu.addItem(update)
        menu.addItem(.separator())
        let quit = menu.addItem(withTitle: "Quit", action: #selector(quitAll), keyEquivalent: "q")
        quit.target = self
        statusItem.menu = menu
        if Bundle(url: appURL)?.object(forInfoDictionaryKey: "IrnBruReleaseBuild") as? Bool == true {
            Task { await Self.watchAppUpdates(item: update, divider: updateDivider) }
        }
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { [weak self] in
            Task { @MainActor in self?.shutDown(quitApp: false) }
        }
        source.resume()
        terminationSignal = source
        log.info("Helper ready; gh credential service initialized")
    }

    private static func watchAppUpdates(item: NSMenuItem, divider: NSMenuItem) async {
        // Check soon after launch, then daily while the status item is running.
        let updater = AppUpdater(owner: "irnbru-pm", repo: "irnbru", sessionConfiguration: GitHubAPI.configuration)
        updater.allowPrereleases = GitHubAPI.acceptsPrereleases()
        var delay: Duration = .seconds(60)
        while !Task.isCancelled {
            do { try await Task.sleep(for: delay) } catch { return }
            delay = .seconds(24 * 60 * 60)
            do {
                let candidate = try await updater.check()
                if let candidate { item.title = "Update IrnBru to v\(candidate.version)" }
                item.isHidden = candidate == nil
                divider.isHidden = item.isHidden
            } catch {
                // Keep a known update visible across a transient failure.
            }
        }
    }

    private func updateWindowItems() {
        guard let menu = statusItem.menu else { return }
        for (id, item) in windowItems where !activeWindows.contains(where: { $0.id == id }) {
            menu.removeItem(item)
            windowItems.removeValue(forKey: id)
        }
        for window in activeWindows {
            let item: NSMenuItem
            if let existing = windowItems[window.id] {
                item = existing
            } else {
                item = NSMenuItem()
                let submenu = NSMenu()
                let end = submenu.addItem(withTitle: "End window", action: #selector(endApprovalWindow(_:)), keyEquivalent: "")
                end.target = self
                end.representedObject = window.id
                item.submenu = submenu
                menu.insertItem(item, at: windowItems.count)
                windowItems[window.id] = item
            }
            item.attributedTitle = Self.windowTitle(window.name, remaining: window.remaining)
        }
    }

    static func windowTitle(_ name: String, remaining: Int) -> NSAttributedString {
        let font = NSFont.menuFont(ofSize: 0)
        let title = NSMutableAttributedString(string: "\(name) · ", attributes: [.font: font])
        // Reserve three digits for the longest supported countdown.
        let seconds = String(remaining)
        let padding = String(repeating: "\u{2007}", count: max(0, 3 - seconds.count))
        title.append(NSAttributedString(string: padding + seconds, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: font.pointSize, weight: .regular)
        ]))
        title.append(NSAttributedString(string: "s left", attributes: [.font: font]))
        return title
    }

    @objc private func endApprovalWindow(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID { endWindow(id) }
    }

    private enum IconFace {
        case top, right, left

        var next: Self {
            switch self {
            case .top: .right
            case .right: .left
            case .left: .top
            }
        }

        // Follow the transparent seams in the 18-point template, measured from the bottom.
        var mask: NSBezierPath {
            let center = NSPoint(x: 9, y: 9.25)
            let left = NSPoint(x: 0, y: 14.75)
            let right = NSPoint(x: 18, y: 14.75)
            let bottom = NSPoint(x: 9, y: 0)
            let points: [NSPoint] = switch self {
            case .top: [left, NSPoint(x: 0, y: 18), NSPoint(x: 18, y: 18), right]
            case .right: [right, NSPoint(x: 18, y: 0), bottom]
            case .left: [bottom, .zero, left]
            }
            let path = NSBezierPath()
            path.move(to: center)
            for point in points { path.line(to: point) }
            path.close()
            return path
        }
    }

    private func flashIcon(_ icon: NSImage) {
        restoreIcon?.cancel()
        let face = nextFlashFace
        nextFlashFace = face.next
        let image = NSImage(size: icon.size, flipped: false) { rect in
            icon.draw(in: rect)
            face.mask.addClip()
            NSColor.black.withAlphaComponent(0.5).setFill()
            rect.fill(using: .destinationOut)
            return true
        }
        image.isTemplate = icon.isTemplate
        statusItem.button?.image = image
        let restore = DispatchWorkItem { [weak self] in self?.statusItem.button?.image = icon }
        restoreIcon = restore
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: restore)
    }

    func menuWillOpen(_ menu: NSMenu) {
        for (item, row) in zip(countItems, ApprovalCounts.shared.rows) {
            item.title = "\(row.label) \(row.count)"
            (item.view as? ApprovalCountView)?.update(row.count)
        }
    }

    @objc private func openApp() {
        NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
    }
    @objc private func checkForUpdates() {
        NSWorkspace.shared.open([Identity.checkForUpdatesURL], withApplicationAt: appURL,
                                configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
    }
    @objc private func quitAll() {
        if confirmQuit() { shutDown(quitApp: true) }
    }

    func confirmQuit() -> Bool {
        guard !quitting, !confirmingQuit else { return false }
        confirmingQuit = true
        defer { confirmingQuit = false }
        var confirmed = false
        MenuBarQuit.request(interruptions: quitInterruptions()) { confirmed = true }
        return confirmed
    }

    private func shutDown(quitApp: Bool) {
        guard !quitting else { return }
        quitting = true
        BlessingService.shared.stop(); github?.stop(); gcloud?.stop(); cf?.stop(); fly?.stop(); cloudServices.forEach { $0.stop() }; aws?.stop(); ssh?.stop(); gpg?.stop()
        listener.suspend()
        guard quitApp else { NSApp.terminate(nil); return }
        // Also reach an open UI whose management connection has already failed.
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: Identity.app) {
            var code: SecCode?
            var requirement: SecRequirement?
            guard SecRequirementCreateWithString(Identity.requirement(for: Identity.app) as CFString, [], &requirement) == errSecSuccess,
                  SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: app.processIdentifier] as CFDictionary, [], &code) == errSecSuccess,
                  let code, let requirement, SecCodeCheckValidity(code, [], requirement) == errSecSuccess else { continue }
            app.terminate()
        }
        server.notifyQuit {
            Task { @MainActor in NSApp.terminate(nil) }
        }
        // A disconnected or wedged UI must not hold the helper open indefinitely.
        Task {
            try? await Task.sleep(for: .seconds(2))
            NSApp.terminate(nil)
        }
    }
}

@MainActor enum MenuBarQuit {
    static func request(interruptions: [String], present: (NSAlert) -> NSApplication.ModalResponse = { alert in
        NSApp.activate()
        return alert.runModal()
    }, stop: () -> Void) {
        if !interruptions.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Quit IrnBru?"
            let names = interruptions.sorted()
            var lines = names.prefix(4).map { name in
                let line = name.components(separatedBy: .newlines).joined(separator: " ")
                return "• " + (line.count > 100 ? String(line.prefix(99)) + "…" : line)
            }
            if names.count > lines.count { lines.append("… and \(names.count - lines.count) more") }
            alert.informativeText = "Quitting would interrupt the following work.\n\n" + lines.joined(separator: "\n")
            let keepRunning = alert.addButton(withTitle: "Keep Running")
            let quit = alert.addButton(withTitle: "Quit")
            quit.hasDestructiveAction = true
            quit.keyEquivalent = ""
            keepRunning.keyEquivalent = "\r"
            alert.window.defaultButtonCell = keepRunning.cell as? NSButtonCell
            guard present(alert) == .alertSecondButtonReturn else { return }
        }
        stop()
    }
}

@main enum HelperMain {
    static func main() {
        if CommandLine.arguments.dropFirst() == ["--check-installer"] {
            Task {
                do {
                    _ = try await InstallationClient().state()
                    exit(EXIT_SUCCESS)
                } catch {
                    FileHandle.standardError.write(Data("Installer check failed: \(error.localizedDescription)\n".utf8))
                    exit(EXIT_FAILURE)
                }
            }
            dispatchMain()
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = HelperDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
