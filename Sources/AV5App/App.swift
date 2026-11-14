import AppKit
import AV5Core
import OSLog
import ServiceManagement

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, AppEvents {
    private var window: NSWindow!
    private var navigation: ToolNavigation!
    private var connection: NSXPCConnection?
    private var deadline: Task<Void, Never>?
    private var requestID = UUID()
    private var starting = false
    private let launchedAt = ContinuousClock.now
    private var measuredFirstConnection = false
    private let status = NSTextField(wrappingLabelWithString: "Starting helper…")
    private let login = NSButton(checkboxWithTitle: "Start menu helper at login", target: nil, action: nil)
    private let packageStatus = NSTextField(wrappingLabelWithString: "GitHub CLI · Checking installation…")
    private let installButton = NSButton(title: "Install GitHub CLI", target: nil, action: nil)
    private let refreshPackageButton = NSButton(title: "Refresh", target: nil, action: nil)
    private let installerButton = NSButton(title: InstallerRegistration.currentActionTitle, target: nil, action: nil)
    private var packagesView: PackagesView!
    private var ghInstallView: PackageInstallView!
    private var updateView: UpdateView!
    private var awsUpdateView: UpdateView!
    private var awsView: GitHubView!
    private var awsCredentialView: AWSCredentialView!
    private var gpgView: GPGView!
    private var scriptsView: ScriptsView!
    private var sshView: SSHView!
    private var githubView: GitHubView!
    private var packageBusy = false
    private var packageRequestID = UUID()
    private let log = Logger(subsystem: Identity.app, category: "lifecycle")

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit IrnBru Window", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        menu.addItem(appItem)
        NSApp.mainMenu = menu
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 780),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "IrnBru"
        window.isReleasedWhenClosed = false
        window.autorecalculatesKeyViewLoop = true
        login.target = self
        login.action = #selector(changeLogin)
        login.isEnabled = false
        let reconnect = NSButton(title: "Reconnect / Recover Helper", target: self, action: #selector(recover))
        let note = NSTextField(wrappingLabelWithString: "Closing this window or pressing ⌘Q leaves the menu helper running. Use its menu to quit both.")
        note.textColor = .secondaryLabelColor
        installButton.target = self; installButton.action = #selector(installGH)
        installButton.isEnabled = false
        refreshPackageButton.target = self; refreshPackageButton.action = #selector(refreshGH)
        installerButton.target = self; installerButton.action = #selector(enableInstaller)
        githubView = GitHubView { [weak self] in
            self?.connection?.remoteObjectProxyWithErrorHandler({ @Sendable _ in }) as? EngineService
        }
        updateView = UpdateView { [weak self] in
            self?.connection?.remoteObjectProxyWithErrorHandler({ @Sendable _ in }) as? EngineService
        }
        awsUpdateView = UpdateView(tool: "aws") { [weak self] in self?.managementPeer() }
        awsView = GitHubView(tool: "aws") { [weak self] in self?.managementPeer() }
        awsCredentialView = AWSCredentialView { [weak self] in self?.managementPeer() }
        gpgView = GPGView { [weak self] in self?.managementPeer() }
        scriptsView = ScriptsView { [weak self] in self?.managementPeer() }
        ghInstallView = PackageInstallView(package: .gh, peer: { [weak self] in self?.managementPeer() }, enableInstaller: { [weak self] in self?.enableInstaller() })
        packagesView = PackagesView(peer: { [weak self] in self?.managementPeer() }, enableInstaller: { [weak self] in self?.enableInstaller() })
        sshView = SSHView { [weak self] in self?.managementPeer() }
        // Keep the existing owners and callbacks while presenting machine-wide controls once.
        githubView.view.removeArrangedSubview(githubView.touchID); githubView.touchID.removeFromSuperview()
        updateView.view.removeArrangedSubview(updateView.defaultAuto); updateView.defaultAuto.removeFromSuperview()
        navigation = ToolNavigation(pages: [
            ("Packages", "shippingbox", [packagesView.view]),
            ("TOOLS", "", []),
            ("GitHub CLI", "terminal", [ToolLayout.section("Installation", [ghInstallView.view, updateView.view]), githubView.view]),
            ("AWS CLI", "cloud", [ToolLayout.section("Installation", [awsUpdateView.view]), ToolLayout.section("Credentials", [awsCredentialView.view]), awsView.view]),
            ("SSH Agent", "key", [sshView.view]),
            ("GPG Signing", "signature", [gpgView.view]),
            ("Irn Scripts", "scroll", [scriptsView.view]),
            ("SETTINGS", "", []),
            ("General", "gearshape", [ToolLayout.section("On this Mac", [login, githubView.touchID]), ToolLayout.section("Tool updates", [updateView.defaultAuto]), ToolLayout.section("Menu bar helper", [status, reconnect, note]), ToolLayout.section("Installer", [installerButton, packageStatus])]),
        ])
        window.contentViewController = navigation
        navigation.packageToolbarItems = packagesView.toolbarItems
        navigation.installToolbar(on: window)
        let viewMenu = NSMenu(title: "View")
        let sidebar = viewMenu.addItem(withTitle: "Toggle Sidebar", action: #selector(NSSplitViewController.toggleSidebar(_:)), keyEquivalent: "s")
        sidebar.keyEquivalentModifierMask = [.command, .control]; sidebar.target = navigation
        let viewItem = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
        viewItem.submenu = viewMenu; menu.addItem(viewItem)
        window.minSize = NSSize(width: 920, height: 620)
        window.setContentSize(NSSize(width: 1040, height: 780))
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        start(recover: false)
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        window.makeKeyAndOrderFront(nil)
        start(recover: false)
        return true
    }
    func applicationWillTerminate(_ notification: Notification) {
        deadline?.cancel()
        connection?.invalidate()
    }
    @objc private func showSettings() { navigation.selectGeneral(); window.makeKeyAndOrderFront(nil) }
    @objc private func recover() { start(recover: true) }

    private func start(recover: Bool) {
        guard !starting else { return }
        starting = true
        status.stringValue = "Connecting to helper…"
        login.isEnabled = false
        Task {
            defer { starting = false }
            do {
                try await LaunchAgent(appURL: Bundle.main.bundleURL).start(recover: recover)
                connect()
            } catch { disconnected(error.localizedDescription) }
        }
    }
    private func connect() {
        requestID = UUID()
        let id = requestID
        connection?.invalidate()
        let peer = NSXPCConnection(machServiceName: Identity.service)
        peer.setCodeSigningRequirement(Identity.requirement(for: Identity.helper))
        peer.remoteObjectInterface = NSXPCInterface(with: EngineService.self)
        peer.exportedInterface = NSXPCInterface(with: AppEvents.self)
        peer.exportedObject = self
        peer.invalidationHandler = { [weak self] in
            Task { @MainActor in
                guard self?.requestID == id else { return }
                self?.disconnected("Helper disconnected. Reconnect to try again.")
            }
        }
        peer.interruptionHandler = peer.invalidationHandler
        connection = peer
        peer.activate()
        armDeadline(id: id)
        let start = ContinuousClock.now
        (peer.remoteObjectProxyWithErrorHandler { @Sendable [weak self] error in
            let message = error.localizedDescription
            Task { @MainActor in
                guard self?.requestID == id else { return }
                self?.disconnected(message)
            }
        } as? EngineService)?.snapshot(version: EngineSnapshot.protocolVersion) { [weak self] data, error in
            Task { @MainActor in
                guard let self, self.requestID == id else { return }
                self.receive(data, error: error)
                self.log.info("Snapshot round trip: \(String(describing: start.duration(to: .now)), privacy: .public)")
            }
        }
    }
    private func armDeadline(id: UUID) {
        deadline?.cancel()
        deadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard let self, self.requestID == id else { return }
            self.disconnected("Helper did not respond. Reconnect to try again.")
            self.connection?.invalidate()
        }
    }
    private func receive(_ data: Data?, error: String?) {
        deadline?.cancel()
        guard let data, let snapshot = try? EngineSnapshot.decode(data) else {
            disconnected(error ?? "Invalid engine response.")
            return
        }
        if !measuredFirstConnection {
            measuredFirstConnection = true
            log.info("Launch to first snapshot: \(String(describing: self.launchedAt.duration(to: .now)), privacy: .public)")
        }
        status.stringValue = "Engine connected · PID \(snapshot.processID)\nStarted \(snapshot.startedAt.formatted(date: .omitted, time: .standard))"
        login.state = snapshot.loginEnabled ? .on : .off
        login.isEnabled = true
        if !packageBusy { refreshGH() }
        updateView.refresh(); awsUpdateView.refresh(); packagesView.refresh(); ghInstallView.refresh()
    }
    private func managementPeer() -> EngineService? {
        connection?.remoteObjectProxyWithErrorHandler { _ in } as? EngineService
    }
    private func disconnected(_ message: String) {
        githubView.invalidate(); awsView.invalidate()
        updateView.invalidate(); awsUpdateView.invalidate(); packagesView.invalidate(); ghInstallView.invalidate()
        deadline?.cancel()
        requestID = UUID()
        packageBusy = false
        let previous = connection
        connection = nil
        previous?.invalidate()
        login.isEnabled = false
        installButton.isEnabled = false
        refreshPackageButton.isEnabled = false
        status.stringValue = "Engine unavailable\n\(message)\nNo credential operations can proceed."
    }
    @objc private func changeLogin() {
        guard let connection else { return }
        login.isEnabled = false
        let id = requestID
        armDeadline(id: id)
        (connection.remoteObjectProxyWithErrorHandler { @Sendable [weak self] error in
            let message = error.localizedDescription
            Task { @MainActor in
                guard self?.requestID == id else { return }
                self?.disconnected(message)
            }
        } as? EngineService)?.setLoginEnabled(login.state == .on, version: EngineSnapshot.protocolVersion) { [weak self] data, error in
            Task { @MainActor in
                guard self?.requestID == id else { return }
                self?.receive(data, error: error)
            }
        }
    }
    private var registeringInstaller = false
    @objc private func enableInstaller() {
        guard !registeringInstaller else { return }
        registeringInstaller = true
        installerButton.isEnabled = false
        packagesView.installerSetupStarted()
        let service = SMAppService.daemon(plistName: "dev.mxcl.irnbru.bru-installer.plist")
        packageRequestID = UUID()
        packageBusy = false
        refreshPackageButton.isEnabled = true
        installButton.isEnabled = false
        packageStatus.stringValue = InstallerRegistration.currentActionTitle.hasPrefix("Update") ? "Updating privileged helper…" : "Enabling privileged helper…"
        Task { @MainActor in
        var registrationMessage: String?
        defer {
            registeringInstaller = false; installerButton.isEnabled = true
            installerButton.title = InstallerRegistration.currentActionTitle
            packagesView.installerSetupFinished(message: registrationMessage)
        }
        do {
            let replacing = service.status == .enabled
            if replacing { try await service.unregister() }
            log.info("Installer registration status before request: \(service.status.rawValue)")
            do {
                try InstallerRegistration.registerIfNeeded(status: service.status) { try service.register() }
            } catch {
                // SMAppService can finish unregister() before registration is ready.
                // Apple DTS: https://developer.apple.com/forums/thread/783539
                let failure = error as NSError
                guard replacing, failure.domain == SMAppServiceErrorDomain,
                      failure.code == 1, service.status != .requiresApproval else { throw error }
                try await Task.sleep(for: .seconds(2))
                try InstallerRegistration.registerIfNeeded(status: service.status) { try service.register() }
            }
            if service.status == .requiresApproval {
                showInstallerApproval()
                registrationMessage = packageStatus.stringValue
            } else if service.status == .enabled {
                refreshGH()
                updateView.refresh(); awsUpdateView.refresh(); packagesView.refresh(); ghInstallView.refresh()
            } else {
                packageStatus.stringValue = "Installer registration did not complete (status \(service.status.rawValue)). Try again."
                registrationMessage = packageStatus.stringValue
            }
        } catch {
            // register() can create a pending approval record and still throw EPERM.
            if service.status == .requiresApproval {
                showInstallerApproval()
                registrationMessage = packageStatus.stringValue
                return
            }
            let failure = error as NSError
            packageStatus.stringValue = "Installer registration failed: \(failure.localizedDescription) (\(failure.domain) \(failure.code))"
            registrationMessage = packageStatus.stringValue
        }
    }
    }
    private func showInstallerApproval() {
        packageStatus.stringValue = "Approve the IrnBru installer in System Settings, then click Refresh."
        SMAppService.openSystemSettingsLoginItems()
    }
    @objc private func refreshGH() { packageOperation(install: false) }
    @objc private func installGH() { packageOperation(install: true) }
    private func packageOperation(install: Bool) {
        guard !packageBusy, let connection else { return }
        packageBusy = true
        installButton.isEnabled = false
        refreshPackageButton.isEnabled = false
        packageStatus.stringValue = install ? "Installing verified GitHub CLI…" : "Checking installation…"
        let id = requestID
        let packageID = UUID()
        packageRequestID = packageID
        let finish: @Sendable (String?, String?) -> Void = { [weak self] result, error in
            Task { @MainActor in
                guard let self else { return }
                guard self.requestID == id, self.packageRequestID == packageID else { return }
                self.packageBusy = false
                self.packageStatus.stringValue = error ?? "GitHub CLI · \(result ?? "Unknown status")"
                self.installButton.isEnabled = error == nil && result == "Not installed"
                self.installButton.isHidden = error == nil && result != "Not installed"
                self.installerButton.isHidden = error == nil
                self.refreshPackageButton.isEnabled = true
            }
        }
        guard let proxy = connection.remoteObjectProxyWithErrorHandler({ error in finish(nil, error.localizedDescription) }) as? EngineService else {
            finish(nil, "Engine unavailable."); return
        }
        if install { proxy.installGH(reply: finish) } else { proxy.ghStatus(reply: finish) }
    }
    nonisolated func showTool(_ tool: String) {
        Task { @MainActor in self.navigation.selectTool(tool); self.window.makeKeyAndOrderFront(nil) }
    }
    nonisolated func helperWillQuit(reply: @escaping @Sendable () -> Void) {
        Task { @MainActor in
            reply()
            NSApp.terminate(nil)
        }
    }
}

@main enum AppMain {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
