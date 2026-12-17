import IrnBruCore
import AppKit
import AppUpdater

@MainActor
final class AppUpdates: NSObject, NSMenuItemValidation {
    private static let releases = URL(string: "https://github.com/irnbru-pm/irnbru/releases")!
    private static let releaseTags = URL(string: "https://api.github.com/repos/irnbru-pm/irnbru/releases/tags")!
    private lazy var updater: AppUpdater = {
        let updater = AppUpdater(owner: "irnbru-pm", repo: "irnbru", sessionConfiguration: GitHubAPI.configuration)
        updater.allowPrereleases = GitHubAPI.acceptsPrereleases()
        return updater
    }()
    private weak var window: NSWindow?
    private var available: Update?
    private var busy = false
    private(set) var isInstalling = false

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
                NSWorkspace.shared.open(await Self.releaseNotesURL(for: update.version))
            }
            guard response == .alertFirstButtonReturn else { return }

            available = nil
            menuItem.title = "Installing Update…"
            try await withInstallationSheet(in: window) {
                let prepared = try await update.prepareInstallation()
                do {
                    try await InstallerUpdate.replaceApplication {
                        try await prepared.installAndRelaunch()
                    }
                } catch {
                    await prepared.discard()
                    throw error
                }
            }
        } catch {
            await NSAlert(error: error).beginSheetModal(for: window)
        }
    }

    func withInstallationSheet(in window: NSWindow, install: () async throws -> Void) async throws {
        let alert = NSAlert()
        alert.messageText = "Updating…"
        alert.informativeText = "IrnBru will relaunch when the update is complete."
        // Suppress the default OK button and its Return shortcut.
        let button = alert.addButton(withTitle: "OK")
        button.isHidden = true
        button.isEnabled = false
        let progress = NSProgressIndicator(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
        progress.style = .spinning
        progress.isIndeterminate = true
        progress.setAccessibilityLabel("Updating IrnBru")
        progress.startAnimation(nil)
        alert.accessoryView = progress
        alert.layout()

        isInstalling = true
        defer { isInstalling = false }
        window.beginSheet(alert.window, completionHandler: nil)
        do {
            try await install()
            // AppUpdater schedules termination on the run loop. Keep the sheet up until then.
        } catch {
            window.endSheet(alert.window)
            throw error
        }
    }

    private static func releaseNotesURL(for version: String) async -> URL {
        // AppUpdater normalizes tags to a version string, so try both published formats.
        let session = URLSession(configuration: GitHubAPI.configuration)
        defer { session.finishTasksAndInvalidate() }
        for tag in ["v\(version)", version] {
            let request = URLRequest(url: releaseTags.appendingPathComponent(tag), timeoutInterval: 5)
            guard let (_, response) = try? await session.data(for: request),
                  let status = (response as? HTTPURLResponse)?.statusCode else { break }
            if status == 200 {
                return releases.appendingPathComponent("tag").appendingPathComponent(tag)
            }
            guard status == 404 else { break }
        }
        return releases
    }

    private func refreshMenu() {
        menuItem.title = available.map { "Update to \($0.version)…" } ?? "Check for Updates…"
    }
}
