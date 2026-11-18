import AppKit
import Darwin
import AV5Core
import AV5Authorization

@MainActor final class AWSCredentialView: NSObject {
    let view = NSStackView()
    private let status = NSTextField(wrappingLabelWithString: "")
    private let peer: () -> EngineService?
    init(peer: @escaping () -> EngineService?) {
        self.peer = peer; super.init()
        view.orientation = .vertical; view.alignment = .leading; view.spacing = 8
        view.addArrangedSubview(NSButton(title: "Add / Replace AWS Credentials…", target: self, action: #selector(add)))
        view.addArrangedSubview(NSButton(title: "Import from ~/.aws/config…", target: self, action: #selector(importConfig)))
        view.addArrangedSubview(status)
    }
    @objc private func importConfig() {
        guard let peer = peer(), let window = view.window, window.attachedSheet == nil else { return }
        do {
            let data = try Self.configCredential()
            let alert = NSAlert()
            alert.messageText = "Import AWS credentials from ~/.aws/config?"
            alert.informativeText = "Copy the access key pair from [default] into IrnBru’s protected Keychain, replacing its current AWS credential. The config file stays unchanged; its plaintext keys remain readable until you remove them."
            alert.addButton(withTitle: "Import and Replace"); alert.addButton(withTitle: "Cancel")
            alert.beginSheetModal(for: window) { [weak self] result in
                guard result == .alertFirstButtonReturn else { return }
                self?.status.stringValue = "Importing AWS credentials…"
                peer.saveAWSCredential(data) { [weak self] error in
                    Task { @MainActor in self?.status.stringValue = error ?? "AWS credentials imported. The source file is unchanged." }
                }
            }
        } catch { status.stringValue = error.localizedDescription }
    }

    static func configCredential(path: String = NSHomeDirectory() + "/.aws/config") throws -> Data {
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw AWSCredentialError.invalidConfig("cannot open ~/.aws/config") }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_mode & 0o022 == 0,
              info.st_size <= 256 * 1024 else {
            throw AWSCredentialError.invalidConfig("expected a user-owned regular config file, at most 256 KiB, without group or other write access")
        }
        var bytes = [UInt8](repeating: 0, count: 256 * 1024 + 1)
        var count = 0
        while count < bytes.count {
            let n = bytes.withUnsafeMutableBytes { read(fd, $0.baseAddress!.advanced(by: count), $0.count - count) }
            if n == 0 { break }
            if n < 0 {
                if errno == EINTR { continue }
                throw AWSCredentialError.invalidConfig("cannot read ~/.aws/config")
            }
            count += n
        }
        guard count <= 256 * 1024, let text = String(bytes: bytes.prefix(count), encoding: .utf8) else {
            throw AWSCredentialError.invalidConfig("expected UTF-8 config of at most 256 KiB")
        }
        return try JSONEncoder().encode(AWSProfileChain.importDefaultCredentials(text))
    }
    @objc private func add() {
        guard let peer = peer(), let window = view.window, window.attachedSheet == nil else { return }
        let alert = NSAlert(); alert.messageText = "Save AWS access key pair?"
        alert.informativeText = "This replaces IrnBru’s default AWS credential. Role profiles continue to use ~/.aws/config. Existing credential files are unchanged."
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
