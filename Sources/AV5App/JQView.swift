import AppKit
import AV5Core
import AV5Installation

@MainActor final class JQView {
    let view = NSStackView()
    private let status = NSTextField(wrappingLabelWithString: "Checking jq installation…")
    private let install = NSButton(title: "Install jq…", target: nil, action: nil)
    private let peer: () -> EngineService?
    private let enableInstaller: () -> Void
    private let installer = NSButton(title: "Enable / Update Installer…", target: nil, action: nil)
    private var busy = false
    private var request = UUID()
    init(peer: @escaping () -> EngineService?, enableInstaller: @escaping () -> Void) {
        self.peer = peer; self.enableInstaller = enableInstaller
        installer.target = self; installer.action = #selector(configureInstaller)
        view.orientation = .vertical; view.alignment = .leading; view.spacing = 12
        let coverage = NSTextField(wrappingLabelWithString: "Protected installation from Homebrew core. No execution or credential gate for jq.")
        let note = NSTextField(wrappingLabelWithString: "Command: /opt/av/av5/bin/jq\nUpdates, removal, and cleanup are disabled for this first integration.")
        note.textColor = .secondaryLabelColor
        install.target = self; install.action = #selector(installJQ); install.isEnabled = false
        let refresh = NSButton(title: "Refresh", target: self, action: #selector(refresh))
        for item in [coverage, status, installer, NSStackView(views: [install, refresh]), note] { view.addArrangedSubview(item) }
    }
    @objc private func configureInstaller() { enableInstaller() }
    func invalidate() {
        request = UUID(); busy = false; install.isEnabled = false
        status.stringValue = "Helper disconnected. Refresh after reconnecting; an approved installation may have completed."
    }
    @objc func refresh() {
        guard !busy else { return }
        request = UUID(); let id = request
        guard let peer = peer() else { status.stringValue = "Connect to the menu helper first."; install.isEnabled = false; return }
        peer.jqInstallationState { [weak self] data, error in
            Task { @MainActor in
                guard let self, self.request == id, !self.busy else { return }
                do {
                    guard let data, data.count <= 8192 else { throw InstallError.message(error ?? "Installer unavailable. Enable or update it from the GitHub CLI page.") }
                    let state = try JSONDecoder().decode(InstallationState.self, from: data)
                    guard state.candidate == JQCatalog.candidate else { throw InstallError.message("Update the installer before installing jq.") }
                    self.installer.isHidden = true
                    self.status.stringValue = state.installed.map { "Installed · \($0.version)" } ?? "Available · \(JQCatalog.version)"
                    self.install.isEnabled = state.installed == nil
                } catch { self.installer.isHidden = false; self.status.stringValue = error.localizedDescription; self.install.isEnabled = false }
            }
        }
    }
    @objc private func installJQ() {
        guard !self.busy, let window = view.window, let peer = peer() else { return }
        let alert = NSAlert()
        alert.messageText = "Install jq \(JQCatalog.version)?"
        alert.informativeText = "Install the reviewed Homebrew jq and oniguruma runtime together in a protected generation. This grants no credential access.\n\nCandidate: \(JQCatalog.digest)"
        alert.addButton(withTitle: "Install jq and Dependency")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn, !self.busy else { return }
            self.busy = true; self.install.isEnabled = false; self.request = UUID()
            let id = self.request
            self.status.stringValue = "Installing jq…"
            peer.installJQ(candidate: JQCatalog.digest) { [weak self] result, failure in
                Task { @MainActor in
                    guard let self, self.request == id else { return }
                    self.busy = false
                    self.status.stringValue = result ?? failure ?? "Installation failed."
                    self.install.isEnabled = result == nil
                    if result != nil { self.refresh() }
                }
            }
        }
    }
}
