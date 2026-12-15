import AppKit
import LocalAuthentication
import LocalAuthenticationEmbeddedUI

/// A scan confirms only the primary action of the window displaying the sensor.
@MainActor package final class ApprovalTouchID: NSObject {
    private let actions: NSStackView
    private static weak var listening: ApprovalTouchID?
    private var sensor: LAAuthenticationView?
    private var confirmed: String?
    private var restore: (() -> Void)?
    private var context: LAContext?
    package var isActive: Bool { context != nil }

    package init(actions: NSStackView) {
        self.actions = actions
    }

    /// Only one request can own the sensor. Never redirect a pending scan to a new card.
    package func listen(_ context: LAContext, beside button: NSButton, action: String) {
        guard Self.listening == nil, !isActive, let window = actions.window, window.isVisible,
              let index = actions.arrangedSubviews.firstIndex(of: button),
              context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else { return }
        Self.listening = self
        let icon = ApprovalAuthenticationView(context: context, controlSize: .small)
        sensor = icon
        icon.toolTip = "Use Touch ID to confirm “" + action + "”"
        actions.insertArrangedSubview(icon, at: index)
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: action) { [weak self, weak icon, weak button] success, _ in
            Task { @MainActor in
                guard let self, let icon, self.sensor === icon else { return }
                self.stopListening()
                guard success, let button, button.isEnabled, !button.isHiddenOrHasHiddenAncestor,
                      let window = button.window, window.isVisible, window.attachedSheet == nil,
                      NSApp.modalWindow == nil || NSApp.modalWindow === window else { return }
                self.confirmed = action
                button.sendAction(button.action, to: button.target)
            }
        }
    }

    private func stopListening() {
        let icon = sensor
        sensor = nil
        if Self.listening === self { Self.listening = nil }
        icon?.context.invalidate()
        icon?.removeFromSuperview()
    }

    package func consumeConfirmation(for action: String) -> Bool {
        stopListening()
        defer { confirmed = nil }
        return confirmed == action
    }

    package func begin(_ context: LAContext, action: String) throws {
        guard !isActive, let window = actions.window, window.isVisible else { throw CancellationError() }
        stopListening()
        self.context = context
        let previous = window.defaultButtonCell
        window.defaultButtonCell = nil
        let visible = actions.arrangedSubviews.filter { !$0.isHidden }
        for view in visible { view.isHidden = true }
        let icon = ApprovalAuthenticationView(context: context, controlSize: .small)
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
        stopListening()
        confirmed = nil
        context?.invalidate()
    }
}

/// On macOS 27.3 the active fingerprint briefly dims to 50% about once a second.
/// Delay just that transition so a sustained change still takes effect. Leave the
/// system view's model opacity, scan feedback and authentication lifecycle alone.
private final class ApprovalAuthenticationView: LAAuthenticationView {
    private var observations: [NSKeyValueObservation] = []

    override func layout() {
        super.layout()
        // LocalAuthentication adds its views asynchronously after evaluation starts.
        observations = subviews.flatMap(observeBrightness)
    }

    private func observeBrightness(_ view: NSView) -> [NSKeyValueObservation] {
        var result = view.subviews.flatMap(observeBrightness)
        guard let layer = view.layer else { return result }
        result.append(layer.observe(\.opacity, options: [.old, .new]) { [weak self] layer, change in
            guard Thread.isMainThread else { return }
            let active = MainActor.assumeIsolated { self?.window?.isKeyWindow == true }
            let key = "IrnBru.touchIDBrightness"
            guard change.oldValue == 1, change.newValue == 0.5, active else {
                layer.removeAnimation(forKey: key)
                return
            }
            let hold = CABasicAnimation(keyPath: "opacity")
            hold.fromValue = 1
            hold.toValue = 1
            hold.duration = 0.1
            hold.fillMode = .backwards
            layer.add(hold, forKey: key)
        })
        return result
    }
}
