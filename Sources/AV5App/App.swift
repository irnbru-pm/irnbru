import AppKit
import AV5Core
import OSLog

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
    private let log = Logger(subsystem: Identity.app, category: "lifecycle")

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit Automic Vault 5 Window", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        menu.addItem(appItem)
        NSApp.mainMenu = menu
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 340),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Automic Vault 5"
        window.isReleasedWhenClosed = false
        window.autorecalculatesKeyViewLoop = true
        let title = NSTextField(labelWithString: "Automic Vault 5")
        title.font = .boldSystemFont(ofSize: 24)
        let detail = NSTextField(wrappingLabelWithString: "Stage 1 · Separate engine and management app\nCredential operations are not implemented yet.")
        detail.textColor = .secondaryLabelColor
        login.target = self
        login.action = #selector(changeLogin)
        login.isEnabled = false
        let reconnect = NSButton(title: "Reconnect / Recover Helper", target: self, action: #selector(recover))
        let note = NSTextField(wrappingLabelWithString: "Closing this window or pressing ⌘Q leaves the menu helper running. Use its menu to quit both.")
        note.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [title, detail, status, login, reconnect, note])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 18
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = window.contentView!
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -28),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 28),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -24),
        ])
        window.minSize = NSSize(width: 500, height: 360)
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
    }
    private func disconnected(_ message: String) {
        deadline?.cancel()
        requestID = UUID()
        let previous = connection
        connection = nil
        previous?.invalidate()
        login.isEnabled = false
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
