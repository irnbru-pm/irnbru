import AppKit
import IrnBruCore
import IrnBruInstallation
import IrnBruUI

@MainActor final class PackageInstallView {
    private let package: ManagedPackage
    let view = NSStackView()
    let status = SetupStatusField(wrappingLabelWithString: "Checking jq installation…")
    private let install = NSButton(title: "Install jq…", target: nil, action: nil)
    private let peer: () -> EngineService?
    private let enableInstaller: () -> Void
    private let installer = NSButton(title: InstallerRegistration.currentActionTitle, target: nil, action: nil)
    private var busy = false
    private var request = UUID()
    init(package: ManagedPackage, compact: Bool = false, peer: @escaping () -> EngineService?, enableInstaller: @escaping () -> Void) {
        self.package = package
        self.peer = peer; self.enableInstaller = enableInstaller
        installer.target = self; installer.action = #selector(configureInstaller)
        view.orientation = .vertical; view.alignment = .leading; view.spacing = 12
        let coverage = NSTextField(wrappingLabelWithString: package == .jq ? "Protected installation from Homebrew core. No execution or credential gate for jq." : "Protected installation from the IrnBru Isotope. Credential permissions are configured below.")
        let note = NSTextField(wrappingLabelWithString: "Command: \(package.command)\n" + "Uninstall from Packages removes all installed versions and their public links.")
        note.textColor = .secondaryLabelColor
        status.stringValue = "Checking \(package.name) installation…"
        install.title = "Install \(package.name)…"
        install.target = self; install.action = #selector(installPackage); install.isEnabled = false
        let refresh = NSButton(title: "Refresh", target: self, action: #selector(refresh))
        let controls: [NSView] = compact ? [status, installer, NSStackView(views: [install, refresh])] : [coverage, status, installer, NSStackView(views: [install, refresh]), note]
        for item in controls { view.addArrangedSubview(item) }
    }
    @objc private func configureInstaller() { enableInstaller() }
    func invalidate() {
        request = UUID(); busy = false; install.isEnabled = false
        status.stringValue = "Helper disconnected. Refresh after reconnecting; an approved installation may have completed."
    }
    @objc func refresh() {
        installer.title = InstallerRegistration.currentActionTitle
        guard !busy else { return }
        request = UUID(); let id = request
        guard let peer = peer() else { status.reportError("Connect to the menu helper first."); install.isEnabled = false; return }
        if package == .jq {
            peer.bottleInventory { [weak self] data, error in
                Task { @MainActor in
                    guard let self, self.request == id, !self.busy else { return }
                    do {
                        guard let data, data.count <= 2 * 1024 * 1024 else { throw InstallError.message(error ?? "Installer unavailable.") }
                        struct Inventory: Decodable {
                            struct Package: Decodable { let name: String; let version: String }
                            let packages: [Package]
                        }
                        let installed = try JSONDecoder().decode(Inventory.self, from: data).packages.first { $0.name == "jq" }
                        self.installer.isHidden = true
                        self.status.stringValue = installed.map { "Installed · \($0.version)" } ?? "Available from Homebrew core"
                        self.install.isEnabled = installed == nil
                    } catch { self.installer.isHidden = false; self.status.reportError(error.localizedDescription); self.install.isEnabled = false }
                }
            }
            return
        }
        peer.packageInstallationState(package.rawValue) { [weak self] data, error in
            Task { @MainActor in
                guard let self, self.request == id, !self.busy else { return }
                do {
                    guard let data, data.count <= 8192 else { throw InstallError.message(error ?? "Installer unavailable. Enable or update it from the GitHub CLI page.") }
                    let state = try JSONDecoder().decode(InstallationState.self, from: data)
                    guard let candidate = self.package.candidate, state.candidate == candidate else { throw InstallError.message("Update the installer before installing this package.") }
                    self.installer.isHidden = true
                    self.status.stringValue = state.installed.map { "Installed · \(self.package.displayVersion($0.version))" } ?? "Available · \(self.package.displayVersion(candidate.version))"
                    self.install.isEnabled = state.installed == nil
                } catch { self.installer.isHidden = false; self.status.reportError(error.localizedDescription); self.install.isEnabled = false }
            }
        }
    }
    @objc private func installPackage() {
        guard !self.busy, let window = view.window, let peer = peer() else { return }
        if package == .jq {
            busy = true; install.isEnabled = false; request = UUID()
            let id = request
            status.stringValue = "Preparing jq for review…"
            peer.installBottle("jq") { [weak self] result, failure in
                Task { @MainActor in
                    guard let self, self.request == id else { return }
                    self.busy = false
                    if let result { self.status.stringValue = result }
                    else { self.status.reportError(failure ?? "Installation failed.") }
                    self.install.isEnabled = result == nil
                    if result != nil { self.refresh() }
                }
            }
            return
        }
        guard let candidate = package.candidate else { return }
        let alert = NSAlert()
        alert.messageText = "Install \(package.name) \(package.displayVersion(candidate.version))?"
        let information = PackageInformationView(frame: NSRect(x: 0, y: 0, width: 480, height: 100))
        information.show(package: package.rawValue)
        alert.accessoryView = information
        alert.informativeText = "Source: \(package.source)\n" + "Includes the existing credential-aware gh integration.\n" + "Installation grants no credential access.\n\nCandidate: \(candidate.digest)"
        alert.addButton(withTitle: "Install GitHub CLI")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn, !self.busy else { return }
            self.busy = true; self.install.isEnabled = false; self.request = UUID()
            let id = self.request
            self.status.stringValue = "Downloading and installing \(self.package.name)…"
            peer.installPackage(self.package.rawValue, candidate: candidate.digest) { [weak self] result, failure in
                Task { @MainActor in
                    guard let self, self.request == id else { return }
                    self.busy = false
                    if let result { self.status.stringValue = result }
                    else { self.status.reportError(failure ?? "Installation failed.") }
                    self.install.isEnabled = result == nil
                    if result != nil { self.refresh() }
                }
            }
        }
    }
}
