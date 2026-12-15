import AppKit
import LocalAuthentication
import LocalAuthenticationEmbeddedUI

/// Replaces the decision buttons only after the user has chosen an action and scope.
@MainActor package final class ApprovalTouchID: NSObject {
    private let actions: NSStackView
    private var restore: (() -> Void)?
    private var context: LAContext?
    package var isActive: Bool { context != nil }

    package init(actions: NSStackView) {
        self.actions = actions
    }

    package func begin(_ context: LAContext, action: String) throws {
        guard !isActive, let window = actions.window, window.isVisible else { throw CancellationError() }
        self.context = context
        let previous = window.defaultButtonCell
        window.defaultButtonCell = nil
        let visible = actions.arrangedSubviews.filter { !$0.isHidden }
        for view in visible { view.isHidden = true }
        let icon = LAAuthenticationView(context: context, controlSize: .small)
        let prompt = NSTextField(labelWithString: "Touch ID · " + action)
        prompt.font = .systemFont(ofSize: 13, weight: .medium)
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelAuthentication))
        cancel.keyEquivalent = "\u{1b}"
        let row = ApprovalLayout.actions(leading: [icon, prompt], trailing: [cancel])
        actions.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: actions.widthAnchor).isActive = true
        restore = { [weak window] in
            row.removeFromSuperview()
            for view in visible { view.isHidden = false }
            window?.defaultButtonCell = previous
        }
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
    }

    package func end() {
        restore?()
        restore = nil
        context = nil
    }

    @objc package func cancelAuthentication() {
        context?.invalidate()
    }
}
