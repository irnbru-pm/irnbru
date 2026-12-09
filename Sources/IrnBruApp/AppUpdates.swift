import AppKit
import AppUpdater

@MainActor
final class AppUpdates: NSObject, NSMenuItemValidation {
    private static let updateInterval: Duration = .seconds(24 * 60 * 60)
    private static let releases = URL(string: "https://github.com/irnbru-pm/irnbru/releases")!
    private static let releaseAPI = URL(string: "https://api.github.com/repos/irnbru-pm/irnbru/releases/tags")!

    private let isReleaseBuild = Bundle.main.object(forInfoDictionaryKey: "IrnBruReleaseBuild") as? Bool == true
    private let isRehearsalBuild = Bundle.main.object(forInfoDictionaryKey: "IrnBruUpdateRehearsal") as? Bool == true
    private lazy var updater: AppUpdater = {
        let updater = AppUpdater(
            owner: "irnbru-pm",
            repo: "irnbru",
            configuration: .init(attestationPolicy: .init(
                workflow: ".github/workflows/release.yml",
                sourceRef: "refs/heads/main"
            )),
            sessionConfiguration: .ephemeral
        )
        updater.allowPrereleases = isRehearsalBuild
        return updater
    }()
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
        guard isReleaseBuild else { return }
        Task { [weak self] in
            while self != nil, !Task.isCancelled {
                await self?.checkInBackground()
                do { try await Task.sleep(for: Self.updateInterval) }
                catch { return }
            }
        }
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

    private func checkInBackground() async {
        guard !busy else { return }
        do {
            let candidate = try await findUpdate()
            guard !busy else { return }
            available = candidate
            refreshMenu()
        } catch {
            // A transient error should leave a previously found update visible.
        }
    }

    private func findUpdate() async throws -> Update? {
        guard let update = try await updater.check() else { return nil }
        let url = Self.releaseAPI.appendingPathComponent(update.version)
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw UpdateReleaseError.metadataUnavailable
        }
        let status = try JSONDecoder().decode(ReleaseStatus.self, from: data)
        guard status.allowsUpdate(rehearsal: isRehearsalBuild) else {
            throw isRehearsalBuild ? UpdateReleaseError.notRehearsal : UpdateReleaseError.notImmutable
        }
        return update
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
            else { update = try await findUpdate() }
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

    struct ReleaseStatus: Decodable {
        let immutable: Bool?
        let prerelease: Bool

        func allowsUpdate(rehearsal: Bool) -> Bool {
            rehearsal ? prerelease && immutable == false : !prerelease && immutable == true
        }
    }

    private enum UpdateReleaseError: LocalizedError {
        case metadataUnavailable
        case notImmutable
        case notRehearsal

        var errorDescription: String? {
            switch self {
            case .metadataUnavailable: "Could not check the release details on GitHub."
            case .notImmutable: "GitHub did not confirm an immutable IrnBru release."
            case .notRehearsal: "This rehearsal build updates to temporary prereleases."
            }
        }
    }
}
