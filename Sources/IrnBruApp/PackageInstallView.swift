import AppKit
import IrnBruCore
import IrnBruInstallation
import IrnBruUI

@MainActor final class PackageInstallView {
    private let package: ManagedPackage
    private var reviewedCandidate: Catalog?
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
                    let candidate = state.candidate
                    try self.package.validate(candidate)
                    self.reviewedCandidate = candidate
                    self.installer.isHidden = true
                    self.status.stringValue = state.installed.map { "Installed · \($0.version)" } ?? "Available · \(candidate.version)"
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
        guard let candidate = reviewedCandidate else { return }
        let information = PackageInformationView(frame: NSRect(x: 0, y: 0, width: 414, height: 32), compact: true)
        information.show(package: package.rawValue)
        let approval = ApprovalConfirmation(package: package.name, version: candidate.version, size: candidate.size,
            verification: "\(package.source) → \(package.command)\nIncludes the gh integration. Installation grants no credential access.", digest: candidate.digest,
            information: information, upgrade: false, isSheet: true)
        window.beginSheet(approval) { [weak self] response in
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
