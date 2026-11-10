import AppKit
import AV5Core
import AV5Installation

@MainActor final class PackageInstallView {
    private let package: ManagedPackage
    let view = NSStackView()
    private let status = NSTextField(wrappingLabelWithString: "Checking jq installation…")
    private let install = NSButton(title: "Install jq…", target: nil, action: nil)
    private let peer: () -> EngineService?
    private let enableInstaller: () -> Void
    private let installer = NSButton(title: "Enable / Update Installer…", target: nil, action: nil)
    private var busy = false
    private var request = UUID()
    init(package: ManagedPackage, peer: @escaping () -> EngineService?, enableInstaller: @escaping () -> Void) {
        self.package = package
        self.peer = peer; self.enableInstaller = enableInstaller
        installer.target = self; installer.action = #selector(configureInstaller)
        view.orientation = .vertical; view.alignment = .leading; view.spacing = 12
        let coverage = NSTextField(wrappingLabelWithString: package == .jq ? "Protected installation from Homebrew core. No execution or credential gate for jq." : "Protected installation from the Automic Vault Isotope. Credential permissions are configured below.")
        let note = NSTextField(wrappingLabelWithString: "Command: \(package.command)\n" + (package == .jq ? "Updates, removal, and cleanup are disabled for this first integration." : "Updates retain old generations. Removal and cleanup remain disabled."))
        note.textColor = .secondaryLabelColor
        status.stringValue = "Checking \(package.name) installation…"
        install.title = "Install \(package.name)…"
        install.target = self; install.action = #selector(installPackage); install.isEnabled = false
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
        peer.packageInstallationState(package.rawValue) { [weak self] data, error in
            Task { @MainActor in
                guard let self, self.request == id, !self.busy else { return }
                do {
                    guard let data, data.count <= 8192 else { throw InstallError.message(error ?? "Installer unavailable. Enable or update it from the GitHub CLI page.") }
                    let state = try JSONDecoder().decode(InstallationState.self, from: data)
                    guard state.candidate == self.package.candidate else { throw InstallError.message("Update the installer before installing this package.") }
                    self.installer.isHidden = true
                    self.status.stringValue = state.installed.map { "Installed · \($0.version)" } ?? "Available · \(self.package.candidate.version)"
                    self.install.isEnabled = state.installed == nil
                } catch { self.installer.isHidden = false; self.status.stringValue = error.localizedDescription; self.install.isEnabled = false }
            }
        }
    }
    @objc private func installPackage() {
        guard !self.busy, let window = view.window, let peer = peer() else { return }
        let alert = NSAlert()
        alert.messageText = "Install \(package.name) \(package.candidate.version)?"
        alert.informativeText = "Source: \(package.source)\n" + (package == .jq ? "Includes the reviewed oniguruma runtime.\n" : "Includes the existing credential-aware gh integration.\n") + "Installation grants no credential access.\n\nCandidate: \(package.candidate.digest)"
        alert.addButton(withTitle: package == .jq ? "Install jq and Dependency" : "Install GitHub CLI")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn, !self.busy else { return }
            self.busy = true; self.install.isEnabled = false; self.request = UUID()
            let id = self.request
            self.status.stringValue = "Installing \(self.package.name)…"
            peer.installPackage(self.package.rawValue, candidate: self.package.candidate.digest) { [weak self] result, failure in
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
