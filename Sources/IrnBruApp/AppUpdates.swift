import AppKit
import AppUpdater

@MainActor
final class AppUpdates: NSObject, NSMenuItemValidation {
    private static let releases = URL(string: "https://github.com/irnbru-pm/irnbru/releases")!
    private let isReleaseBuild = Bundle.main.object(forInfoDictionaryKey: "IrnBruReleaseBuild") as? Bool == true
    private lazy var updater = AppUpdater(owner: "irnbru-pm", repo: "irnbru", sessionConfiguration: .ephemeral)
    private weak var window: NSWindow?
    private var available: Update?
    private var busy = false

    lazy var menuItem: NSMenuItem = {
        let item = NSMenuItem(title: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "")
        item.target = self
        return item
    }()

    func start(window: NSWindow) {
        self.window = window
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        !busy && window?.attachedSheet == nil
    }

    @objc func checkForUpdates() {
        guard !busy, let window, window.attachedSheet == nil else { return }
        busy = true
        menuItem.title = "Checking for Updates…"
        Task { await presentUpdate(in: window) }
    }

    private func presentUpdate(in window: NSWindow) async {
        defer {
            busy = false
            refreshMenu()
        }
        do {
            guard isReleaseBuild else {
                let alert = NSAlert()
                alert.messageText = "Install an IrnBru release to receive updates"
                alert.addButton(withTitle: "View Releases")
                alert.addButton(withTitle: "Cancel")
                if await alert.beginSheetModal(for: window) == .alertFirstButtonReturn {
                    NSWorkspace.shared.open(Self.releases)
                }
                return
            }
            let update: Update?
            if let available { update = available }
            else { update = try await updater.check() }
            guard let update else {
                let alert = NSAlert()
                alert.messageText = "IrnBru is up to date"
                await alert.beginSheetModal(for: window)
                return
            }
            available = update
            let alert = NSAlert()
            alert.messageText = "IrnBru \(update.version) is available"
            alert.informativeText = "Install the update and relaunch IrnBru?"
            alert.addButton(withTitle: "Install and Relaunch")
            alert.addButton(withTitle: "Later")
            alert.addButton(withTitle: "Release Notes")
            let response = await alert.beginSheetModal(for: window)
            if response == .alertThirdButtonReturn {
                NSWorkspace.shared.open(Self.releases.appendingPathComponent("tag").appendingPathComponent(update.version))
            }
            guard response == .alertFirstButtonReturn else { return }

            available = nil
            menuItem.title = "Installing Update…"
            let prepared = try await update.prepareInstallation()
            do {
                try await InstallerUpdate.replaceApplication {
                    try await prepared.installAndRelaunch()
                }
            } catch {
                await prepared.discard()
                throw error
            }
        } catch {
            await NSAlert(error: error).beginSheetModal(for: window)
        }
    }

    private func refreshMenu() {
        menuItem.title = available.map { "Update to \($0.version)…" } ?? "Check for Updates…"
    }
}
