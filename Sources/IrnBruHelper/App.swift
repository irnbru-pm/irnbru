import AppKit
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
    private let grantDisplay = GrantDisplay()
    private var github: GitHubService?
    private var aws: AWSService?
    private var gpg: GPGService?
    private var ssh: SSHService?
    private var appURL: URL!
    private var terminationSignal: DispatchSourceSignal?
    private var quitting = false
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
        let defaults = UserDefaults.standard
        let enabled = defaults.object(forKey: "startAtLogin") as? Bool ?? true
        do { try agent.setLoginEnabled(enabled) }
        catch { log.error("Could not configure login startup: \(error.localizedDescription)") }
        let approvals = ToolApprovals()
        approvals.openDetails = { [weak self] in self?.server.showTool("gh"); self?.openApp() }
        let awsApprovals = ToolApprovals(tool: .aws)
        awsApprovals.machineAuthentication = { try await approvals.authenticate() }
        awsApprovals.machineRevision = { approvals.currentRevision }
        awsApprovals.machineTouchID = { approvals.requiresTouchID }
        awsApprovals.openDetails = { [weak self] in self?.server.showTool("aws"); self?.openApp() }
        let ssh = SSHService(authentication: approvals)
        self.ssh = ssh
        ssh.openDetails = { [weak self] in self?.server.showTool("ssh"); self?.openApp() }
        let gpg = GPGService(authentication: approvals, appURL: appURL)
        self.gpg = gpg
        gpg.openDetails = { [weak self] slot in self?.server.showTool(GPGConfiguration.gateID(slot)); self?.openApp() }
        aws = AWSService(approvals: awsApprovals)
        github = GitHubService(approvals: approvals)
        var credentialServiceStarted = false
        do { try BlessingService.shared.start(authentication: approvals); try github?.start(); try aws?.start(); try gpg.start(); credentialServiceStarted = true }
        catch { log.error("Credential service unavailable: \(error.localizedDescription)") }
        let engine = Engine(loginEnabled: FileManager.default.fileExists(atPath: agent.loginURL.path), credentialOperationsAvailable: credentialServiceStarted && approvals.isAvailable) { enabled in
            try agent.setLoginEnabled(enabled)
            UserDefaults.standard.set(enabled, forKey: "startAtLogin")
        }
        server = Server(engine: engine, approvals: approvals, awsApprovals: awsApprovals, ssh: ssh, gpg: gpg)
        packages = PackageServer(server: server)
        let updates = server.updates
        PackageSnapshotCache.shared.start { key in
            switch key {
            case "inventory":
                let client = BottleInstallationClient(); defer { client.close() }
                return try await client.inventory()
            case "updates": return try await HomebrewUpdates.check()
            default: return try await updates.snapshot(tool: key)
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
        var ghGrants: [IrnBruAuthorization.GrantSummary] = []
        var gpgGrants: [Int: [IrnBruAuthorization.GrantSummary]] = [:]
        var awsGrants: [IrnBruAuthorization.GrantSummary] = []
        let refreshGrants = { [weak self] in
            let grants = ghGrants + awsGrants + gpgGrants.values.flatMap { $0 }
            self?.grantDisplay.update(grants)
            self?.statusItem.button?.title = grants.isEmpty ? "" : "Write Access"
        }
        grantDisplay.action = { id, action in
            if let slot = gpgGrants.first(where: { $0.value.contains { $0.id == id } })?.key { try? gpg.gates[slot]?.controlTemporary(id, action: action) }
            else if awsGrants.contains(where: { $0.id == id }) { try? awsApprovals.controlTemporary(id, action: action) }
            else { try? approvals.controlTemporary(id, action: action) }
        }
        approvals.grantsChanged = { ghGrants = $0; refreshGrants() }
        gpg.grantsChanged = { gpgGrants[$0] = $1; refreshGrants() }
        awsApprovals.grantsChanged = { awsGrants = $0; refreshGrants() }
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
        menu.addItem(.separator())
        let quit = menu.addItem(withTitle: "Quit", action: #selector(quitAll), keyEquivalent: "q")
        quit.target = self
        statusItem.menu = menu
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { [weak self] in
            Task { @MainActor in self?.quitAll() }
        }
        source.resume()
        terminationSignal = source
        log.info("Helper ready; gh credential service initialized")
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
    @objc private func quitAll() {
        guard !quitting else { return }
        quitting = true
        BlessingService.shared.stop(); github?.stop(); aws?.stop(); ssh?.stop(); gpg?.stop()
        listener.suspend()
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
