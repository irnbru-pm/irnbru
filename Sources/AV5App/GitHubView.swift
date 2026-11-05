import AppKit
import AV5Core
import AV5Authorization

@MainActor final class GitHubView: NSObject {
    let view = NSStackView()
    private let requests = NSPopUpButton()
    private let credentials = NSTextField(wrappingLabelWithString: "GitHub credentials unavailable")
    private let details = NSTextView()
    private let error = NSTextField(wrappingLabelWithString: "")
    private var state: ApprovalSnapshot?
    private var inFlight = false
    private let peer: () -> EngineService?
    private var timer: Timer?
    private let allow = NSButton(title: "Allow", target: nil, action: nil)
    private let deny = NSButton(title: "Deny", target: nil, action: nil)

    init(peer: @escaping () -> EngineService?) {
        self.peer = peer
        super.init()
        view.orientation = .vertical; view.alignment = .leading; view.spacing = 10
        let title = NSTextField(labelWithString: "GitHub CLI · Credentials and approvals")
        title.font = .boldSystemFont(ofSize: 16)
        requests.target = self; requests.action = #selector(selectRequest)
        details.isEditable = false; details.isSelectable = true
        details.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        let scroll = NSScrollView(); scroll.documentView = details; scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.heightAnchor.constraint(equalToConstant: 160).isActive = true
        details.autoresizingMask = [.width]; details.isVerticallyResizable = true
        details.textContainer?.widthTracksTextView = true
        allow.target = self; allow.action = #selector(approve)
        deny.target = self; deny.action = #selector(reject)
        error.textColor = .systemRed
        for item in [title, credentials, requests, scroll, NSStackView(views: [deny, allow]), error] { view.addArrangedSubview(item) }
        scroll.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        selectRequest()
    }
    func refresh() {
        guard !inFlight, let peer = peer() else { return }
        inFlight = true
        peer.approvalState { [weak self] data, failure in
            Task { @MainActor in
                guard let self else { return }; self.inFlight = false
                guard let data, data.count <= 1024 * 1024, let snapshot = try? JSONDecoder().decode(ApprovalSnapshot.self, from: data) else {
                    self.error.stringValue = failure ?? "Invalid approval state."
                    self.allow.isEnabled = false; self.deny.isEnabled = false
                    return
                }
                let selected = self.selectedID
                self.state = snapshot
                self.credentials.stringValue = snapshot.credentials.isEmpty ? "No AV5 GitHub credentials. Use the managed gh auth login command to add one." : "Credentials: " + snapshot.credentials.joined(separator: ", ")
                self.requests.removeAllItems()
                for request in snapshot.requests {
                    self.requests.addItem(withTitle: "\(request.launcher) · \(request.classification)")
                    self.requests.lastItem?.representedObject = request.id.uuidString
                }
                if let index = snapshot.requests.firstIndex(where: { $0.id == selected }) { self.requests.selectItem(at: index) }
                self.error.stringValue = snapshot.error ?? ""
                self.selectRequest()
            }
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(5))
            self?.inFlight = false
        }
    }
    private var selectedID: UUID? { (requests.selectedItem?.representedObject as? String).flatMap(UUID.init(uuidString:)) }
    @objc private func selectRequest() {
        let request = state?.requests.first { $0.id == selectedID }
        details.string = request.map { "\($0.title)\n\n\($0.details)" } ?? "No pending GitHub approvals."
        allow.isEnabled = request != nil; deny.isEnabled = request != nil
    }
    @objc private func approve() { decide("allow") }
    @objc private func reject() { decide("deny") }
    private func decide(_ action: String) {
        guard let id = selectedID, let peer = peer() else { return }
        allow.isEnabled = false; deny.isEnabled = false
        peer.decideApproval(id.uuidString, action: action, configuration: nil) { [weak self] failure in
            Task { @MainActor in
                self?.error.stringValue = failure ?? ""
                self?.refresh()
            }
        }
    }
}
