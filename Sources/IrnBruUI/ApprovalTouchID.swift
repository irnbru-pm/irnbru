import AppKit
import LocalAuthentication
import LocalAuthenticationEmbeddedUI

/// A scan confirms only the primary action of the window displaying the sensor.
@MainActor package final class ApprovalTouchID: NSObject {
    private let actions: NSStackView
    private static weak var listening: ApprovalTouchID?
    private var sensor: LAAuthenticationView?
    private var restoreButtons: (() -> Void)?
    private var restart: (() -> Void)?
    package lazy var duration = NSButton(checkboxWithTitle: "Allow matching requests for 2 minutes",
                                         target: self, action: #selector(changeDuration))
    private var confirmed: String?
    private var restore: (() -> Void)?
    private var context: LAContext?
    package var isActive: Bool { context != nil }

    package init(actions: NSStackView) {
        self.actions = actions
    }

    private func instruction(_ verb: String) -> NSTextField {
        let label = NSTextField(labelWithString: verb + " with Touch ID")
        label.font = ApprovalLayout.actionFont
        return label
    }

    @objc private func changeDuration() {
        // A scan started for one scope must never confirm a different scope.
        guard let restart else { return }
        stopListening()
        restart()
    }

    /// Only one request can own the sensor. Never redirect a pending scan to a new card.
    package func listen(_ makeContext: @escaping () -> LAContext, beside button: NSButton, action: String,
                        required: Bool = false, timedButton: NSButton? = nil) {
        guard sensor == nil, !isActive else { return }
        let context = makeContext()
        guard Self.listening == nil, let window = actions.window, window.isVisible,
              let index = actions.arrangedSubviews.firstIndex(of: button),
              context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else {
            if timedButton != nil { duration.isHidden = true }
            return
        }
        Self.listening = self
        let icon = ApprovalAuthenticationView(context: context, controlSize: .small)
        sensor = icon
        let timed = required && timedButton != nil && duration.state == .on
        let selected = timed ? (timedButton ?? button) : button
        let reason = timed ? "Allow for 2 minutes" : action
        icon.toolTip = "Use Touch ID to confirm “" + reason + "”"
        if required {
            let previous = window.defaultButtonCell
            window.defaultButtonCell = nil
            let label = instruction("Authorize")
            button.isHidden = true
            timedButton?.isHidden = true
            actions.addArrangedSubview(label)
            actions.addArrangedSubview(icon)
            if let timedButton {
                duration.isHidden = false
                restart = { [weak self] in
                    self?.listen(makeContext, beside: button, action: action, required: true, timedButton: timedButton)
                }
            }
            restoreButtons = { [weak window, weak self] in
                label.removeFromSuperview()
                button.isHidden = false
                if let timedButton {
                    timedButton.isHidden = false
                    self?.duration.isHidden = true
                }
                window?.defaultButtonCell = previous
            }
        } else {
            actions.insertArrangedSubview(icon, at: index)
        }
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason) { [weak self, weak icon, weak selected] success, _ in
            Task { @MainActor in
                guard let self, let icon, self.sensor === icon else { return }
                guard success, let selected, selected.isEnabled, required || !selected.isHidden,
                      let window = icon.window, window.isVisible, window.attachedSheet == nil,
                      NSApp.modalWindow == nil || NSApp.modalWindow === window else {
                    self.stopListening()
                    return
                }
                // Keep the successful scan on screen until the owner dismisses the
                // window or replaces the review with progress.
                self.restart = nil
                self.confirmed = reason
                if !selected.sendAction(selected.action, to: selected.target) {
                    self.cancelAuthentication()
                }
            }
        }
    }

    private func stopListening() {
        let icon = sensor
        sensor = nil
        if Self.listening === self { Self.listening = nil }
        icon?.context.invalidate()
        icon?.removeFromSuperview()
        restoreButtons?()
        restoreButtons = nil
        restart = nil
    }

    package func consumeConfirmation(for action: String) -> Bool {
        defer { confirmed = nil }
        if confirmed == action { return true }
        stopListening()
        return false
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
        let prompt = instruction(action)
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelAuthentication))
        cancel.keyEquivalent = "\u{1b}"
        let row = ApprovalLayout.actions(leading: [cancel], trailing: [])
        row.addArrangedSubview(prompt)
        row.addArrangedSubview(icon)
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
        cancelAuthentication()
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
