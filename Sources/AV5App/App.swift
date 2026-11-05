import AppKit
import AV5Core
import OSLog
import ServiceManagement

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, AppEvents {
    private var window: NSWindow!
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
    private let installerButton = NSButton(title: "Enable / Update Installer…", target: nil, action: nil)
    private var updateView: UpdateView!
    private var awsUpdateView: UpdateView!
    private var awsView: GitHubView!
    private var awsCredentialView: AWSCredentialView!
    private var gpgView: GPGView!
    private var sshView: SSHView!
    private var githubView: GitHubView!
    private var packageBusy = false
    private var packageRequestID = UUID()
    private let log = Logger(subsystem: Identity.app, category: "lifecycle")

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit Automic Vault 5 Window", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        menu.addItem(appItem)
        NSApp.mainMenu = menu
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 880),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Automic Vault 5"
        window.isReleasedWhenClosed = false
        window.autorecalculatesKeyViewLoop = true
        let title = NSTextField(labelWithString: "Automic Vault 5")
        title.font = .boldSystemFont(ofSize: 24)
        let detail = NSTextField(wrappingLabelWithString: "Stage 6 · GitHub, AWS CLI, SSH Agent and GPG Signing")
        detail.textColor = .secondaryLabelColor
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
        let packageActions = NSStackView(views: [installButton, refreshPackageButton, installerButton])
        packageActions.spacing = 10
        let packageNote = NSTextField(wrappingLabelWithString: "Command: /opt/av/av5/bin/gh\nUpdates retain old generations. Removal and cleanup remain disabled.")
        packageNote.textColor = .secondaryLabelColor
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
        sshView = SSHView { [weak self] in self?.managementPeer() }
        let stack = NSStackView(views: [title, detail, status, login, reconnect, packageStatus, packageActions, packageNote, updateView.view, githubView.view, awsUpdateView.view, awsCredentialView.view, awsView.view, sshView.view, gpgView.view, note])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 18
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = window.contentView!
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        let document = NSView()
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        content.addSubview(scroll)
        document.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: content.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -28),
            stack.topAnchor.constraint(equalTo: document.topAnchor, constant: 28),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -24),
        ])
        window.minSize = NSSize(width: 700, height: 600)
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
        updateView.refresh(); awsUpdateView.refresh()
    }
    private func managementPeer() -> EngineService? {
        connection?.remoteObjectProxyWithErrorHandler { _ in } as? EngineService
    }
    private func disconnected(_ message: String) {
        updateView.invalidate(); awsUpdateView.invalidate()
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
    @objc private func enableInstaller() {
        let service = SMAppService.daemon(plistName: "com.automicvault.av5.installer.plist")
        packageRequestID = UUID()
        packageBusy = false
        refreshPackageButton.isEnabled = true
        installButton.isEnabled = false
        packageStatus.stringValue = "Registering installer…"
        Task { @MainActor in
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
            } else if service.status == .enabled {
                refreshGH()
                updateView.refresh(); awsUpdateView.refresh()
            } else {
                packageStatus.stringValue = "Installer registration did not complete (status \(service.status.rawValue)). Try Enable Installer again."
            }
        } catch {
            // register() can create a pending approval record and still throw EPERM.
            if service.status == .requiresApproval {
                showInstallerApproval()
                return
            }
            let failure = error as NSError
            packageStatus.stringValue = "Installer registration failed: \(failure.localizedDescription) (\(failure.domain) \(failure.code))"
        }
    }
    }
    private func showInstallerApproval() {
        packageStatus.stringValue = "Approve the AV5 installer in System Settings, then click Refresh."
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
                self.refreshPackageButton.isEnabled = true
            }
        }
        guard let proxy = connection.remoteObjectProxyWithErrorHandler({ error in finish(nil, error.localizedDescription) }) as? EngineService else {
            finish(nil, "Engine unavailable."); return
        }
        if install { proxy.installGH(reply: finish) } else { proxy.ghStatus(reply: finish) }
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
