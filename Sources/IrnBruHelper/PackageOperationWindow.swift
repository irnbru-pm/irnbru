import AppKit
import IrnBruInstallation
import IrnBruAuthorization
import IrnBruUI

/// CLI requests show only approval; GUI requests keep progress in the same window.
@MainActor final class PackageOperationWindow: NSObject, NSWindowDelegate {
    private static var failures: [ObjectIdentifier: PackageOperationWindow] = [:]
    private static var active: PackageOperationWindow?
    private let body = NSStackView()
    private lazy var viewport = ApprovalLayout.viewport(body)
    private lazy var bodyHeight = viewport.heightAnchor.constraint(equalToConstant: 0)
    private let stack = NSStackView()
    private let progressHeight: CGFloat = 200
    let window: NSWindow
    private let title = ApprovalLayout.title("")
    let status = NSTextField(wrappingLabelWithString: "Checking installed packages…")
    let spinner = NSProgressIndicator()
    private let timedButton = NSButton(title: ApprovalDuration.standard.allowTitle, target: nil, action: nil)
    private(set) var rememberApproval = false
    let confirmButton = NSButton(title: "", target: nil, action: nil)
    let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private let requesterRow: NSView
    private let details = NSStackView()
    let disclosure = NSButton()
    private let more = NSPopUpButton(frame: .zero, pullsDown: true)
    private var decision: CheckedContinuation<Void, any Error>?
    private var cancelOperation: (() -> Void)?
    private(set) var canceled = false
    private var finished = false
    private(set) var selectedHooks: [String] = []
    private var reviewDetails: PackageReviewDetails?
    private var touchID: ApprovalTouchID!
    private var approved = false
    private let approvalOnly: Bool

    init(name: String, action: String, approvalOnly: Bool = false,
         requester: ExecutionEvidence? = nil, cancel: @escaping () -> Void) throws {
        guard Self.active == nil, !PackageReview.reviewing else { throw InstallError.message("Another package operation window is open.") }
        self.approvalOnly = approvalOnly
        requesterRow = ApprovalLayout.packageRequester(requester) ?? ApprovalLayout.section("Unverified requester")
        more.isHidden = true
        requesterRow.isHidden = true
        window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: ApprovalLayout.reviewWidth, height: progressHeight),
                         styleMask: approvalOnly ? [.titled, .closable, .nonactivatingPanel] : [.titled, .closable],
                         backing: .buffered, defer: false)
        super.init()
        Self.active = self
        PackageReview.reviewing = true
        cancelOperation = cancel
        window.title = "\(action) \(name)"
        ApprovalLayout.style(window)
        window.hidesOnDeactivate = false
        window.delegate = self
        title.stringValue = window.title
        status.font = .systemFont(ofSize: 13)
        status.isSelectable = true
        status.maximumNumberOfLines = 0
        status.textColor = .secondaryLabelColor
        spinner.style = .spinning; spinner.controlSize = .small
        let progress = NSStackView(views: [spinner, status])
        progress.alignment = .centerY; progress.spacing = 10
        details.orientation = .vertical; details.alignment = .leading; details.isHidden = true
        confirmButton.title = action; confirmButton.isHidden = true
        confirmButton.bezelStyle = .rounded; confirmButton.target = self; confirmButton.action = #selector(approve)
        cancelButton.bezelStyle = .rounded; cancelButton.target = self; cancelButton.action = #selector(Self.cancel)
        cancelButton.keyEquivalent = "\u{1b}"
        timedButton.isHidden = true; timedButton.target = self; timedButton.action = #selector(approveTimed)
        disclosure.isHidden = true
        disclosure.target = self
        disclosure.action = #selector(toggleDetails)
        ApprovalLayout.styleMore(more)
        more.addItem(withTitle: "Show Verification")
        more.target = self
        more.action = #selector(showVerification)
        let buttons = ApprovalLayout.actions(leading: [cancelButton, more], trailing: [confirmButton, timedButton])
        confirmButton.bezelColor = .controlAccentColor
        touchID = ApprovalTouchID(actions: buttons)
        let header = ApprovalLayout.packageHeading(title, subtitle: progress, disclosure: disclosure)
        let sections: [NSView] = [requesterRow, header, details]
        body.orientation = .vertical; body.alignment = .leading; body.spacing = ApprovalLayout.spacing
        for section in sections { body.addArrangedSubview(section) }
        ApprovalLayout.fill(sections, in: body)
        bodyHeight.isActive = true
        touchID.duration.isHidden = true
        let views = [viewport, touchID.duration, ApprovalLayout.divider(), buttons]
        for view in views { stack.addArrangedSubview(view) }
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = ApprovalLayout.spacing
        ApprovalLayout.install(stack, in: window.contentView!)
        ApprovalLayout.fill(views, in: stack)
        status.preferredMaxLayoutWidth = title.preferredMaxLayoutWidth
        spinner.startAnimation(nil)
        if !approvalOnly { showApprovalPanel() }
    }
    func retryPackages(_ names: [String], upgrading: Bool) {
        approved = false
        cancelButton.isEnabled = true
        selectedHooks = []
        reviewDetails = nil
        for view in details.arrangedSubviews { view.removeFromSuperview() }
        confirmButton.title = upgrading ? "Upgrade" : "Install"
        window.title = confirmButton.title + " " + (names.count == 1 ? names[0] : "\(names.count) packages")
        title.stringValue = window.title
        progress("Retrying after a package failed…")
    }
    func beginApprovedOperation() {
        approved = true
        disclosure.isHidden = true
        cancelButton.isEnabled = false
        window.level = .normal
        fitApprovalPanel(height: progressHeight)
    }
    func progress(_ message: String) {
        guard !finished, !canceled, decision == nil else { return }
        status.stringValue = message
        spinner.isHidden = false; spinner.startAnimation(nil)
        if !approved && !approvalOnly { fitApprovalPanel() }
    }
    private func fitApprovalPanel(height preferred: CGFloat? = nil) {
        let frame = window.frame
        ApprovalLayout.fitReview(in: window, stack: stack, body: body, bodyHeight: bodyHeight, preferred: preferred)
        window.setFrameTopLeftPoint(NSPoint(x: frame.minX, y: frame.maxY))
    }
    private func showApprovalPanel() {
        let screen = (window.isVisible ? window.screen ?? NSScreen.main : NSScreen.main)?.visibleFrame
        fitApprovalPanel()
        PackageReview.positionApproval(window, within: screen)
        ApprovalPresentation.shared.show(window, takingFocus: !approvalOnly && NSApp.isActive)
    }
    func review(_ review: BottleReview?, managed: [ManagedPackage] = [], catalogs: [ManagedPackage: Catalog] = [:], requested: Set<String> = [], windowSummary: ApprovalSummary? = nil, proposedCommands: [String: Set<String>] = [:], finalReview: String? = nil, authentication: ToolApprovals? = nil, willPresent: () -> Void) async throws {
        guard !canceled else { throw InstallError.canceled }
        guard !finished else { throw InstallError.message("Package operation is no longer active.") }
        let followUp = finalReview != nil || review?.downloadSize != nil
        if followUp {
            approved = false
            cancelButton.isEnabled = true
            for view in details.arrangedSubviews { details.removeArrangedSubview(view); view.removeFromSuperview() }
            confirmButton.title = review?.upgrading == true ? "Upgrade" : "Install"
            window.title = review?.upgrading == true ? "Confirm Upgrade" : "Confirm Installation"
            title.stringValue = window.title
        }
        let initialInstall = !followUp && confirmButton.title == "Install"
        let content = PackageReviewDetails(review: review, managed: managed, catalogs: catalogs, installing: initialInstall, proposedCommands: proposedCommands)
        reviewDetails = content
        let total = content.packageCount
        details.addArrangedSubview(content)
        content.widthAnchor.constraint(equalTo: details.widthAnchor).isActive = true
        content.heightAnchor.constraint(equalToConstant: content.frame.height).isActive = true
        let compact = !followUp && content.compactSummary != nil
        disclosure.isHidden = !compact
        disclosure.state = .off
        details.isHidden = compact
        if compact, let review {
            window.title = confirmButton.title + " " + review.requested
            title.stringValue = window.title
            content.showVerification()
        }
        status.stringValue = review?.removing == true ? "Removes installed files and links." :
            (content.compactSummary ?? "No credential access granted.")
        if review?.cleaning == true {
            window.title = "Clean Up Inactive Versions"
            title.stringValue = window.title
            status.stringValue = "Delete the listed inactive versions for all users. Active versions and public links will be kept."
        }
        spinner.stopAnimation(nil); spinner.isHidden = true
        if initialInstall {
            let subject = total > 1 ? "\(total) packages" : managed.first?.name ?? review?.requested ?? ""
            window.title = "Install \(subject)"
            title.stringValue = window.title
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
                status.stringValue = "\(counts.joined(separator: ", "))."
            }
        }
        if !proposedCommands.isEmpty {
            status.stringValue += " Includes the listed tap commands. Changes require another review."
        }
        if let name = review?.npmPackageName {
            let removing = review?.removing == true
            let version = review?.packages.first?.version ?? ""
            let action = removing ? "Uninstall" : "Install"
            window.title = "\(action) \(name)@\(version)"
            title.stringValue = window.title
            status.stringValue = removing ? "Remove this global npm package for all users." :
                (name == "npm" ? "Activate this prepared version of npm and npx for all users." :
                 "Install this global npm package under /opt/bru for all users of this Mac.")
        }
        if let name = review?.goPackagePath ?? review?.cargoCrateName {
            let packageKind = review?.cargoCrateName == nil ? "Go command" : "Cargo package"
            let removing = review?.removing == true
            let version = review?.packages.first?.version ?? ""
            window.title = "\(removing ? "Uninstall" : "Install") \(name)@\(version)"
            title.stringValue = window.title
            status.stringValue = removing ? "Remove this \(packageKind) for all users." :
                "Install this \(packageKind) under /opt/bru for all users of this Mac."
        }
        if let review, let channel = review.rustChannel, let package = review.packages.first {
            describeRustChange(review, channel: channel, package: package)
        }
        if review?.formulaReviews != nil {
            status.stringValue = "Installs the staged files under /opt/bru."
        }
        if let finalReview, let review {
            status.stringValue = finalReview
            content.showFinalFiles(for: review)
        }
        if let size = review?.downloadSize {
            window.title = size.inputs == nil ? "Approve larger download" : "Review additional downloads"
            title.stringValue = window.title
            confirmButton.title = "Allow Download"
            status.stringValue = size.inputs.map { "Review the " + String($0.count) + " additional download destinations before continuing." } ?? ("Allow up to " + size.formattedLimit + " for this artifact?")
        }
        if let running = review?.running, !running.isEmpty {
            if review?.rustChannel != nil {
                status.stringValue += "\nRunning on the current toolchain: " + running.joined(separator: ", ") + ". Restart these processes to use the updated toolchain."
            } else {
                window.title = "Upgrade Running Packages"
                title.stringValue = window.title
                confirmButton.title = "Upgrade Anyway"
                status.stringValue = (finalReview.map { $0 + "\n" } ?? "") + "Currently running: " + running.joined(separator: ", ") + ". Restart after upgrading."
            }
        }
        if !followUp, let review, !review.upgrading, review.removing != true, review.cleaning != true, let formula = SandboxedFormula.qualifiedName(for: review.requested) {
            let action = initialInstall ? "Install" : window.title
            window.title = "\(action) \(formula)"
            title.stringValue = window.title
        }
        if let publishers = TapPublisherReview(review) {
            status.stringValue += "\n" + publishers.summary
        }
        if let windowSummary {
            rememberApproval = windowSummary.opensWindowByDefault
            touchID.duration.title = windowSummary.approvalDuration.touchIDTitle
            timedButton.title = windowSummary.approvalDuration.allowTitle
            timedButton.isHidden = !windowSummary.offersWindowChoice
            confirmButton.title = windowSummary.primaryAllowTitle
            if let notice = windowSummary.windowNotice { status.stringValue += "\n" + notice }
        }
        try await withCheckedThrowingContinuation { continuation in
            decision = continuation
            more.isHidden = false
            requesterRow.isHidden = false
            confirmButton.isHidden = false
            showApprovalPanel()
            if let authentication {
                touchID.listen(authentication.makeTouchIDContext, beside: confirmButton,
                               action: rememberApproval ? timedButton.title : confirmButton.title,
                               required: authentication.requiresTouchID, timedButton: timedButton.isHidden ? nil : timedButton)
                if !touchID.duration.isHidden { fitApprovalPanel() }
            }
            ApprovalChime.play(takesFocus: window.isKeyWindow)
            willPresent()
        }
        guard !finished, !canceled else { throw InstallError.canceled }
        let action = rememberApproval ? timedButton.title : confirmButton.title
        try await authentication?.authenticate(in: touchID, action: action)
        guard !finished, !canceled else { throw InstallError.canceled }
        if approvalOnly { window.orderOut(nil) }
        touchID.end()
        timedButton.isHidden = true; confirmButton.isHidden = true
        more.isHidden = true
        requesterRow.isHidden = true
        details.isHidden = true
        beginApprovedOperation()
        progress("Applying approval…")
    }
    private func describeRustChange(_ review: BottleReview, channel: String, package: BottleReview.Package) {
        let version = package.version
        let toolchain = version == channel ? "Rust \(version)" : "Rust \(version) (\(channel))"
        let previous = review.previous.first { $0.name == package.name }
        if review.removing == true {
            window.title = "Uninstall \(toolchain)"
            confirmButton.title = "Uninstall"
            status.stringValue = "Remove this toolchain for all users of this Mac."
        } else if previous?.version == version, let changes = review.rustChanges {
            if changes.added == ["rust-src"], changes.removed.isEmpty {
                window.title = "Add Rust standard library source to Rust \(version)"
                confirmButton.title = "Add rust-src"
                status.stringValue = "Install rust-src for the \(channel) toolchain for all users of this Mac."
            } else {
                window.title = "Change components for \(toolchain)"
                confirmButton.title = "Apply Changes"
                status.stringValue = "Apply the component and target changes listed below for all users of this Mac."
            }
        } else {
            let action = previous == nil ? "Install" : previous?.version == version ? "Reinstall" : "Update"
            window.title = "\(action) \(toolchain)"
            confirmButton.title = action
            status.stringValue = "\(action) this toolchain for all users of this Mac."
        }
        title.stringValue = window.title
    }
    @objc private func showVerification() {
        guard decision != nil, let reviewDetails else { return }
        reviewDetails.showVerification()
        disclosure.state = .on
        toggleDetails()
        reviewDetails.scrollToVisible(reviewDetails.tabs.frame)
    }

    @objc private func toggleDetails() {
        details.isHidden = disclosure.state == .off
        fitApprovalPanel()
        if let screen = window.screen?.visibleFrame, window.frame.minY < screen.minY {
            window.setFrameOrigin(NSPoint(x: window.frame.minX, y: screen.minY))
        }
    }

    @objc private func approveTimed() { guard decision != nil else { return }; rememberApproval = true; approve() }
    @objc func approve() {
        guard let decision, !canceled, !finished else { return }
        selectedHooks = reviewDetails?.selectedHooks ?? []
        self.decision = nil
        decision.resume()
    }
    @objc func cancel() {
        guard !approved || finished else { return }
        window.close()
    }
    func showResult(_ report: PackageBatchResult) {
        finish(report.details, summary: report.summary)
    }
    func fail(_ message: String) {
        finish(String(message.prefix(2048)), summary: nil)
    }
    private func finish(_ message: String, summary: String?) {
        guard !canceled, !finished else { return }
        touchID.end()
        finished = true
        decision?.resume(throwing: InstallError.message(message)); decision = nil
        if approvalOnly { window.close(); return }
        Self.failures[ObjectIdentifier(self)] = self
        releaseReview()
        if let summary {
            window.title = summary
            title.stringValue = summary
        }
        status.stringValue = message
        spinner.stopAnimation(nil); spinner.isHidden = true
        disclosure.isHidden = true
        more.isHidden = true
        requesterRow.isHidden = true
        details.isHidden = true; timedButton.isHidden = true; confirmButton.isHidden = true
        cancelButton.title = "Close"; cancelButton.isEnabled = true
        window.level = .normal
        fitApprovalPanel()
        if let screen = window.screen?.visibleFrame, window.frame.minY < screen.minY {
            window.setFrameOrigin(NSPoint(x: window.frame.minX, y: screen.minY))
        }
    }
    func complete() { finished = true; window.close() }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        !approved || finished
    }
    func windowWillClose(_ notification: Notification) {
        touchID.cancelAuthentication()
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
