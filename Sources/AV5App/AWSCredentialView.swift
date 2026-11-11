import AppKit
import AV5Core
import AV5Authorization

@MainActor final class AWSCredentialView: NSObject {
    let view = NSStackView()
    private let status = NSTextField(wrappingLabelWithString: "AWS uses its own protected default access key pair. Existing AV4 and ~/.aws credentials are not imported automatically.")
    private let peer: () -> EngineService?
    init(peer: @escaping () -> EngineService?) {
        self.peer = peer; super.init()
        view.orientation = .vertical; view.alignment = .leading; view.spacing = 8
        view.addArrangedSubview(NSButton(title: "Add / Replace AWS Credentials…", target: self, action: #selector(add)))
        view.addArrangedSubview(NSButton(title: "Import AWS Credentials from AV4…", target: self, action: #selector(importAV4)))
        view.addArrangedSubview(status)
    }
    @objc private func importAV4() {
        guard let peer = peer(), let window = view.window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = "Import AWS credentials from AV4?"
        alert.informativeText = "AV4 will ask you to approve the transfer. This replaces IrnBru’s default AWS credential and leaves AV4’s credentials and policies unchanged."
        alert.addButton(withTitle: "Import and Replace"); alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] result in
            guard result == .alertFirstButtonReturn else { return }
            self?.status.stringValue = "Waiting for AV4 approval…"
            peer.importAV4AWSCredential { [weak self] error in
                Task { @MainActor in self?.status.stringValue = error ?? "AWS credentials imported into IrnBru’s private Keychain." }
            }
        }
    }
    @objc private func add() {
        guard let peer = peer(), let window = view.window, window.attachedSheet == nil else { return }
        let alert = NSAlert(); alert.messageText = "Save AWS access key pair?"
        alert.informativeText = "This replaces IrnBru’s default AWS credential. Role profiles continue to use ~/.aws/config. AV4 and existing credential files are unchanged."
        alert.addButton(withTitle: "Save Credentials"); alert.addButton(withTitle: "Cancel")
        let access = NSTextField(), secret = NSSecureTextField()
        access.placeholderString = "Access key ID"; access.setAccessibilityLabel("AWS access key ID")
        secret.placeholderString = "Secret access key"; secret.setAccessibilityLabel("AWS secret access key")
        let fields = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 64))
        access.frame = NSRect(x: 0, y: 36, width: 360, height: 28)
        secret.frame = NSRect(x: 0, y: 0, width: 360, height: 28)
        fields.addSubview(access)
        fields.addSubview(secret)
        access.nextKeyView = secret
        alert.accessoryView = fields
        alert.window.initialFirstResponder = access
        alert.beginSheetModal(for: window) { [weak self] result in
            guard result == .alertFirstButtonReturn else { return }
            guard !access.stringValue.isEmpty, !secret.stringValue.isEmpty,
                  let data = try? JSONEncoder().encode(AWSCredentials(accessKeyID: access.stringValue, secretAccessKey: secret.stringValue)) else { self?.status.stringValue = "Both fields are required."; return }
            access.stringValue = ""; secret.stringValue = ""
            peer.saveAWSCredential(data) { [weak self] error in Task { @MainActor in self?.status.stringValue = error ?? "AWS credential saved in IrnBru’s private Keychain." } }
        }
    }
}
