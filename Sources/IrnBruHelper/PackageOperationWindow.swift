import AppKit
import IrnBruInstallation
import IrnBruAuthorization

/// CLI requests show only approval; GUI requests keep progress in the same window.
@MainActor final class PackageOperationWindow: NSObject, NSWindowDelegate {
    private static var failures: [ObjectIdentifier: PackageOperationWindow] = [:]
    private static var active: PackageOperationWindow?
    private let stack = NSStackView()
    private let margin: CGFloat = 16
    private let progressHeight: CGFloat = 200
    let window: NSWindow
    private let title = NSTextField(labelWithString: "")
    let status = NSTextField(wrappingLabelWithString: "Checking installed packages…")
    let spinner = NSProgressIndicator()
    private let timedButton = NSButton(title: "Allow for 2 minutes", target: nil, action: nil)
    private(set) var rememberApproval = false
    let confirmButton = NSButton(title: "", target: nil, action: nil)
    let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private let details = NSStackView()
    private var decision: CheckedContinuation<Void, any Error>?
    private var cancelOperation: (() -> Void)?
    private(set) var canceled = false
    private var finished = false
    private(set) var selectedHooks: [String] = []
    private var reviewDetails: PackageReviewDetails?
    private var approved = false
    private let approvalOnly: Bool

    init(name: String, action: String, approvalOnly: Bool = false, cancel: @escaping () -> Void) throws {
        guard Self.active == nil, !PackageReview.reviewing else { throw InstallError.message("Another package operation window is open.") }
        self.approvalOnly = approvalOnly
        window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: PackageReviewDetails.width + 2 * margin, height: progressHeight),
                         styleMask: approvalOnly ? [.titled, .closable, .nonactivatingPanel] : [.titled, .closable],
                         backing: .buffered, defer: false)
        super.init()
        Self.active = self
        PackageReview.reviewing = true
        cancelOperation = cancel
        window.title = "\(action) \(name)"
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.delegate = self
        title.stringValue = window.title
        title.font = .boldSystemFont(ofSize: 16)
        status.font = .systemFont(ofSize: 13)
        status.isSelectable = true
        status.maximumNumberOfLines = 6
        spinner.style = .spinning; spinner.controlSize = .small
        let progress = NSStackView(views: [spinner, status])
        progress.alignment = .centerY; progress.spacing = 10
        details.orientation = .vertical; details.alignment = .leading; details.isHidden = true
        confirmButton.title = action; confirmButton.isHidden = true
        confirmButton.bezelStyle = .rounded; confirmButton.target = self; confirmButton.action = #selector(approve)
        cancelButton.bezelStyle = .rounded; cancelButton.target = self; cancelButton.action = #selector(Self.cancel)
        cancelButton.keyEquivalent = "\u{1b}"
        timedButton.isHidden = true; timedButton.target = self; timedButton.action = #selector(approveTimed)
        let buttons = NSStackView(views: [cancelButton, confirmButton, timedButton]); buttons.spacing = 8
        for view in [title, progress, details, buttons] { stack.addArrangedSubview(view) }
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        window.contentView!.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor, constant: margin),
            stack.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor, constant: -margin),
            stack.topAnchor.constraint(equalTo: window.contentView!.topAnchor, constant: margin),
            title.widthAnchor.constraint(equalTo: stack.widthAnchor),
            progress.widthAnchor.constraint(equalTo: stack.widthAnchor),
            status.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -30)
        ])
        spinner.startAnimation(nil)
        if !approvalOnly { showApprovalPanel() }
    }
    func beginApprovedOperation() {
        approved = true
        cancelButton.isEnabled = false
        window.level = .normal
        window.setContentSize(NSSize(width: window.frame.width, height: progressHeight))
    }
    func progress(_ message: String) {
        guard !finished, !canceled, decision == nil else { return }
        status.stringValue = message
        spinner.isHidden = false; spinner.startAnimation(nil)
        if !approved && !approvalOnly { fitApprovalPanel() }
    }
    private func fitApprovalPanel() {
        window.contentView?.layoutSubtreeIfNeeded()
        let frame = window.frame
        let height = ceil(stack.fittingSize.height) + 2 * margin
        guard window.contentRect(forFrameRect: frame).height != height else { return }
        window.setContentSize(NSSize(width: frame.width, height: height))
        window.setFrameTopLeftPoint(NSPoint(x: frame.minX, y: frame.maxY))
    }
    private func showApprovalPanel() {
        let screen = (window.isVisible ? window.screen ?? NSScreen.main : NSScreen.main)?.visibleFrame
        fitApprovalPanel()
        PackageReview.positionApproval(window, within: screen)
        if !approvalOnly && NSApp.isActive { window.makeKeyAndOrderFront(nil) }
        else { window.orderFrontRegardless() }
    }
    func review(_ review: BottleReview?, managed: [ManagedPackage] = [], requested: Set<String> = [], windowSummary: ApprovalSummary? = nil, publishing: Bool = false, willPresent: () -> Void) async throws {
        guard !canceled else { throw InstallError.canceled }
        guard !finished else { throw InstallError.message("Package operation is no longer active.") }
        if publishing {
            approved = false
            cancelButton.isEnabled = true
            for view in details.arrangedSubviews { details.removeArrangedSubview(view); view.removeFromSuperview() }
            window.title = "Publish commands"
            title.stringValue = window.title
            confirmButton.title = "Publish"
        }
        let content = PackageReviewDetails(review: review, managed: managed, installing: confirmButton.title == "Install")
        reviewDetails = content
        let total = content.packageCount
        content.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([content.widthAnchor.constraint(equalToConstant: content.frame.width),
                                     content.heightAnchor.constraint(equalToConstant: content.frame.height)])
        details.addArrangedSubview(content); details.isHidden = false
        status.stringValue = review?.removing == true ? "Review the installed files and links to remove." : "Review packages and installation notes. Downloads begin after approval. No credential access is granted."
        spinner.stopAnimation(nil); spinner.isHidden = true
        if confirmButton.title == "Install" {
            let subject = total > 1 ? "\(total) packages" : managed.first?.name ?? review?.requested ?? ""
            window.title = "Install \(subject)"
            title.stringValue = window.title
            if total > 1 { confirmButton.title = "Install \(total) Packages" }
            let requestedBottles = Set(review?.requested.components(separatedBy: "\n") ?? [])
            let requestedCount = managed.count + requestedBottles.subtracting(content.installedNames).count
            let alreadyInstalled = requested.subtracting(managed.map(\.packageName)).subtracting(review?.packages.map(\.name) ?? [])
                .union(content.installedNames).count
            let dependencies = total - requestedCount
            if dependencies > 0 || alreadyInstalled > 0 {
                let noun = dependencies == 1 ? "dependency" : "dependencies"
                var counts = ["\(requestedCount) requested"]
                if dependencies > 0 { counts.append("\(dependencies) \(noun)") }
                if alreadyInstalled > 0 { counts.append("\(alreadyInstalled) already installed") }
                status.stringValue = "\(counts.joined(separator: ", ")). Downloads begin after approval. No credential access is granted."
            }
        }
        if let name = review?.npmPackageName {
            let removing = review?.removing == true
            let version = review?.packages.first?.version ?? ""
            let action = removing ? "Uninstall" : "Install"
            window.title = "\(action) \(name)@\(version)"
            title.stringValue = window.title
            status.stringValue = removing ? "Remove this global npm package for all users." :
                (name == "npm" ? "Activate this prepared version of npm and npx for all users." :
                 "Publish this prepared npm package under /opt/bru for all users.")
        }
        if let name = review?.goPackagePath ?? review?.cargoCrateName {
            let packageKind = review?.cargoCrateName == nil ? "Go command" : "Cargo package"
            let removing = review?.removing == true
            let version = review?.packages.first?.version ?? ""
            window.title = "\(removing ? "Uninstall" : "Install") \(name)@\(version)"
            title.stringValue = window.title
            status.stringValue = removing ? "Remove this \(packageKind) for all users." :
                "Publish this prepared \(packageKind) under /opt/bru for all users."
        }
        if let channel = review?.rustChannel {
            let removing = review?.removing == true
            let version = review?.packages.first?.version ?? ""
            window.title = "\(removing ? "Uninstall" : "Publish") Rust \(version) (\(channel))"
            title.stringValue = window.title
            status.stringValue = removing ? "Remove this Rust toolchain for all users." : "Publish this prepared toolchain for all users."
        }
        if review?.formulaReviews != nil {
            status.stringValue = "Review the downloads, pinned formula source and staged paths before publishing under /opt/bru."
        }
        if publishing { status.stringValue = "Review the prepared commands before publishing them under /opt/bru." }
        if let size = review?.downloadSize {
            window.title = size.inputs == nil ? "Approve larger download" : "Review additional downloads"
            title.stringValue = window.title
            confirmButton.title = "Allow Download"
            status.stringValue = size.inputs.map { "Review the " + String($0.count) + " additional download destinations before continuing." } ?? ("Allow up to " + size.formattedLimit + " for this artifact?")
        }
        if let running = review?.running, !running.isEmpty {
            window.title = "Upgrade Running Packages"
            title.stringValue = window.title
            confirmButton.title = "Upgrade Anyway"
            status.stringValue = "Currently running: " + running.joined(separator: ", ") + ". Restart these processes after upgrading to use the new version."
        }
        if let windowSummary {
            rememberApproval = windowSummary.opensWindowByDefault
            timedButton.isHidden = !windowSummary.offersWindowChoice
            confirmButton.title = windowSummary.primaryAllowTitle
            if let notice = windowSummary.windowNotice { status.stringValue += "\n" + notice }
        }
        try await withCheckedThrowingContinuation { continuation in
            decision = continuation
            confirmButton.isHidden = false
            showApprovalPanel()
            ApprovalChime.play()
            willPresent()
        }
    }
    @objc private func approveTimed() { rememberApproval = true; approve() }
    @objc func approve() {
        guard let decision, !canceled, !finished else { return }
        selectedHooks = reviewDetails?.selectedHooks ?? []
        self.decision = nil
        timedButton.isHidden = true; confirmButton.isHidden = true
        details.isHidden = true
        beginApprovedOperation()
        if approvalOnly { window.orderOut(nil) }
        progress("Authenticating approval…")
        decision.resume()
    }
    @objc func cancel() {
        guard !approved || finished else { return }
        window.close()
    }
    func fail(_ message: String) {
        guard !canceled, !finished else { return }
        finished = true
        decision?.resume(throwing: InstallError.message(message)); decision = nil
        if approvalOnly { window.close(); return }
        Self.failures[ObjectIdentifier(self)] = self
        releaseReview()
        status.stringValue = String(message.prefix(2048))
        spinner.stopAnimation(nil); spinner.isHidden = true
        details.isHidden = true; timedButton.isHidden = true; confirmButton.isHidden = true
        cancelButton.title = "Close"; cancelButton.isEnabled = true
        window.level = .normal
        window.setContentSize(NSSize(width: window.frame.width, height: 260))
    }
    func complete() { finished = true; window.close() }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        !approved || finished
    }
    func windowWillClose(_ notification: Notification) {
        if !finished && !canceled {
            canceled = true
            decision?.resume(throwing: InstallError.canceled)
            decision = nil
            cancelOperation?()
        }
        cancelOperation = nil
        Self.failures.removeValue(forKey: ObjectIdentifier(self))
        releaseReview()
    }
    private func releaseReview() {
        if Self.active === self { Self.active = nil; PackageReview.reviewing = false }
    }
}
