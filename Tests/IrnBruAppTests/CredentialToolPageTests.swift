import AppKitTestSupport
import AppKit
import SwiftUI
@testable import IrnBruAuthorization
import IrnBruUI
import Testing
@testable import IrnBruApp

@Test @MainActor func credentialToolSettingsAreVisibleInSeparateGroups() throws {
    startTestApplication()
    let credentials = NSView()
    let execution = GitHubView { nil }
    let page = CredentialToolPage(homepage: "https://example.invalid", source: "https://example.invalid/source",
        protections: [], credentials: [credentials], execution: execution)

    #expect(page.arrangedSubviews.compactMap { ($0 as? NSTextField)?.stringValue } == ["Credentials", "Execution Control", "Authorization History"])
    for controls in [credentials, execution.view, execution.history] {
        let group = try #require(controls.superview as? NSStackView)
        #expect(page.arrangedSubviews.contains(group))
        #expect(group.arrangedSubviews == [controls])
        #expect(!controls.isHiddenOrHasHiddenAncestor)
        #expect(group.layer?.borderWidth == 0)
    }
}

@Test @MainActor func pendingApprovalsShareHistoryWithCompletedEvents() {
    startTestApplication()
    let gate = GitHubView(tool: "aws") { nil }
    defer { gate.stopRefreshing() }
    let requests = ["Terminal", "portal-sessiond"].map { launcher in
        ApprovalSummary(id: UUID(), title: "Allow AWS credential use?", credential: "default",
            launcher: launcher, classification: "Read Only", details: "Process chain",
            remembersApproval: false, canDenyTwoMinutes: false)
    }
    let event = GateEvent(gate: "aws", outcome: .allowed, operation: "Read Only",
        launcher: "Terminal", details: "Approved by user.")
    var snapshot = ApprovalSnapshot(requests: requests, credentials: [], policy: GateConfiguration(), error: nil)
    gate.render(snapshot)
    #expect(gate.history.rootView.pending == requests)
    #expect(gate.history.rootView.events.isEmpty)

    snapshot = ApprovalSnapshot(requests: [requests[1]], credentials: [], policy: snapshot.policy, error: nil)
    snapshot.history = [event]
    gate.render(snapshot)
    #expect(gate.history.rootView.pending == [requests[1]])
    #expect(gate.history.rootView.events == [event])
    gate.invalidate()
    #expect(gate.history.rootView.pending.isEmpty)
}

@Test @MainActor func sidebarBadgeCountsOnlyOpenGrantsForItsTool() throws {
    let savedPage = UserDefaults.standard.string(forKey: "selectedNavigationPage")
    defer { UserDefaults.standard.set(savedPage, forKey: "selectedNavigationPage") }
    startTestApplication()
    let gate = GitHubView(tool: "aws") { nil }
    defer { gate.stopRefreshing() }
    let page = CredentialToolPage(homepage: "https://example.invalid", source: "https://example.invalid",
        protections: [], credentials: [], execution: gate)
    let navigation = ToolNavigation(pages: [
        ("Packages", "shippingbox", []), ("AWS CLI", "cloud", [page]), ("Azure CLI", "cloud", [])
    ])
    let table = NSTableView()
    func badge(_ row: Int) -> String? {
        navigation.tableView(table, viewFor: nil, row: row)?.toolTip
    }
    var snapshot = ApprovalSnapshot(requests: [], credentials: [], policy: GateConfiguration(), error: nil)
    snapshot.grants = [GrantSummary(id: UUID(), name: "default", remaining: 60),
                       GrantSummary(id: UUID(), name: "work", remaining: 90)]
    gate.render(snapshot)
    #expect(badge(1) == "2 open grants")
    #expect(badge(2) == nil)
    _ = navigation.view
    navigation.setInstalledPackages(["awscli"])
    navigation.selectPackages()
    let cell = try #require(navigation.tableView(table, viewFor: nil, row: 1) as? NSTableCellView)
    let image = try #require(cell.subviews.compactMap { $0 as? NSImageView }.first { $0 !== cell.imageView })
    let count = try #require(cell.subviews.compactMap { $0 as? NSTextField }.first { $0 !== cell.textField })
    #expect(!image.isHidden && count.isHidden)
    navigation.selectTool("aws")
    #expect(image.isHidden && !count.isHidden)
    #expect(count.stringValue == "2")
    #expect(count.textColor == .secondaryLabelColor)
    #expect(count.accessibilityLabel() == "open grants")
    snapshot.grants.removeLast()
    gate.render(snapshot)
    #expect(badge(1) == "1 open grant")
    #expect(count.stringValue == "1")
    #expect(count.accessibilityLabel() == "open grant")
    navigation.selectPackages()
    #expect(!image.isHidden && count.isHidden)
    snapshot.grants.removeAll()
    gate.render(snapshot)
    #expect(badge(1) == nil)
    snapshot.grants = [GrantSummary(id: UUID(), name: "default", remaining: 10)]
    gate.render(snapshot)
    gate.invalidate()
    #expect(badge(1) == nil)
}

@Test @MainActor func credentialToolToolbarFollowsSidebarSelection() throws {
    startTestApplication()
    let key = "selectedNavigationPage"
    let saved = UserDefaults.standard.object(forKey: key)
    defer { UserDefaults.standard.set(saved, forKey: key) }
    UserDefaults.standard.set("GitHub CLI", forKey: key)
    let github = CredentialToolPage(homepage: "https://example.invalid/github", source: "https://example.invalid/github/source",
        protections: [], credentials: [], execution: GitHubView { nil })
    let gcloudGate = GitHubView(tool: "gcloud") { nil }
    let gcloud = CredentialToolPage(homepage: "https://example.invalid/gcloud", source: "https://example.invalid/gcloud/source",
        protections: [], credentials: [gcloudGate.oauthAccounts], execution: gcloudGate)
    let awsCredentials = AWSCredentialView { nil }
    let awsGate = GitHubView(tool: "aws") { nil }
    let login = NSHostingView(rootView: AWSSignInOptions())
    let aws = CredentialToolPage(homepage: "https://example.invalid/aws", source: "https://example.invalid/aws/source",
        protections: ["Stores AWS access keys in protected Keychain custody."], signInOptions: login, credentials: [awsCredentials.view], execution: awsGate, additionalToolbarItems: [awsCredentials.refreshItem])
    let ssh = SSHView { nil }
    let navigation = ToolNavigation(pages: [
        ("Packages", "shippingbox", [NSView()]),
        ("GitHub CLI", "terminal", [github]),
        ("AWS CLI", "cloud", [aws]),
        ("Google Cloud CLI", "cloud", [gcloud]),
        ("SSH Agent", "key", [ssh.view]),
        ("General", "gearshape", []),
    ])
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 620),
        styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    window.contentViewController = navigation
    navigation.installToolbar(on: window)

    #expect(window.title == "Packages")
    let sidebar = try #require((navigation.splitViewItems[0].viewController.view as? NSScrollView)?.documentView as? NSTableView)
    #expect(sidebar.hiddenRowIndexes == IndexSet([1, 2, 3]))
    navigation.setInstalledPackages(["gh", "awscli", "gcloud-cli"])
    #expect(sidebar.hiddenRowIndexes.isEmpty)
    #expect(window.title == "GitHub CLI")
    #expect(window.toolbar?.items.filter { $0.target === github }.map(\.label) == ["Homepage", "Source on GitHub"])
    navigation.selectTool("gcloud")
    #expect(window.title == "Google Cloud CLI")
    #expect(gcloudGate.policyTable.window === window)
    #expect(window.toolbar?.items.filter { $0.target === gcloud }.map(\.label) == ["Homepage", "Source on GitHub"])
    navigation.selectTool("aws")
    #expect(window.title == "AWS CLI")
    #expect(window.toolbar?.items.contains(awsCredentials.refreshItem) == true)
    #expect(window.toolbar?.items.filter { $0.target === aws }.map(\.label) == ["Homepage", "Source on GitHub"])
    #expect(window.toolbar?.items.contains { $0.target === github } == false)
    let profiles = try #require(awsCredentials.view.arrangedSubviews.first as? NSScrollView)
    let header = try #require(aws.arrangedSubviews.first)
    #expect(login.isDescendant(of: header))
    let accessories = try #require(login.superview as? NSStackView)
    let preview = try #require(accessories.arrangedSubviews.last)
    let headerRow = try #require(accessories.superview as? NSStackView)
    let text = try #require(headerRow.arrangedSubviews.first as? NSStackView)
    let bullet = try #require(text.arrangedSubviews.last as? NSTextField)
    for width in [920, 1316] {
        window.setContentSize(NSSize(width: width, height: 620))
        navigation.view.layoutSubtreeIfNeeded()
        let viewport = try #require(aws.enclosingScrollView)
        #expect(abs(aws.frame.width - (viewport.contentSize.width - 56)) <= 1)
        #expect(abs(profiles.frame.width - (aws.frame.width - 36)) <= 1)
        #expect(abs(awsGate.policyTable.frame.width - profiles.frame.width) <= 1)
        let top: KeyPath<CGRect, CGFloat> = headerRow.isFlipped ? \.minY : \.maxY
        #expect(abs(text.frame[keyPath: top] - accessories.frame[keyPath: top]) <= 1)
        #expect(abs(login.frame.height - preview.frame.height) <= 1)
        let previewRight = preview.convert(preview.bounds, to: header).maxX
        #expect(abs(previewRight - (header.bounds.width - 18)) <= 1)
        let accessoryWidth: CGFloat = width == 920 ? 240 : 500
        #expect(abs(bullet.alignmentRect(forFrame: bullet.frame).width - (header.bounds.width - 36 - 20 - accessoryWidth)) <= 1)
    }
    navigation.selectTool("ssh")
    #expect(window.toolbar?.items.contains(awsCredentials.refreshItem) == false)
    let toolbar = try #require(window.toolbar)
    #expect(toolbar.items.map(\.itemIdentifier) == [.flexibleSpace, .toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, .init("LauncherIdentifiers")])
    #expect(window.title == "SSH Agent" && window.titleVisibility == .visible)
    let card = try #require(ssh.view.arrangedSubviews.first as? NSStackView)
    let row = try #require(card.arrangedSubviews.first as? NSStackView)
    let toggle = try #require(row.arrangedSubviews.last as? NSSwitch)
    #expect(toggle.controlSize == .regular)
    #expect(toggle.window === window)
    let content = try #require(row.arrangedSubviews.first as? NSStackView)
    let columns = try #require(content.arrangedSubviews.last as? NSStackView)
    let table = try #require(ssh.table.enclosingScrollView)
    let footer = try #require(ssh.view.arrangedSubviews.compactMap { $0 as? NSStackView }.first {
        $0.arrangedSubviews.contains { ($0 as? NSButton)?.title == "Copy Public Key" }
    })
    let actions = try #require(footer.arrangedSubviews.last)
    for width in [920, 1316] {
        window.setContentSize(NSSize(width: width, height: 620))
        navigation.view.layoutSubtreeIfNeeded()
        let fields = columns.arrangedSubviews.compactMap { $0 as? NSTextField }
        #expect(fields.count == 3)
        for (left, right) in zip(fields, fields.dropFirst()) {
            #expect(right.frame.minX > left.frame.maxX)
            #expect(abs(left.frame.width - right.frame.width) <= 1)
        }
        #expect(table.frame.minX == card.frame.minX)
        #expect(table.frame.maxX == card.frame.maxX)
        #expect(abs(actions.convert(actions.bounds, to: ssh.view).maxX - card.frame.maxX) <= 1)
    }
    navigation.setInstalledPackages(["awscli"])
    navigation.selectTool("gh")
    #expect(window.title == "SSH Agent")
    navigation.selectTool("aws")
    #expect(window.title == "AWS CLI")
    navigation.setInstalledPackages([])
    #expect(window.title == "Packages")
    #expect(window.toolbar?.items.contains { $0.target === aws } == false)
}

@Test @MainActor func sidebarWidthSurvivesPageSelection() {
    startTestApplication()
    let key = "selectedNavigationPage"
    let saved = UserDefaults.standard.object(forKey: key)
    defer { UserDefaults.standard.set(saved, forKey: key) }
    UserDefaults.standard.set("Packages", forKey: key)
    let github = CredentialToolPage(homepage: "https://example.invalid", source: "https://example.invalid/source",
        protections: [], credentials: [], execution: GitHubView { nil })
    let navigation = ToolNavigation(pages: [
        ("Packages", "shippingbox", [NSView()]),
        ("GitHub CLI", "terminal", [github]),
    ])
    navigation.setInstalledPackages(["gh", "awscli"])
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1316, height: 800),
        styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.contentViewController = navigation
    window.setContentSize(NSSize(width: 1316, height: 800))
    navigation.installToolbar(on: window)
    let split = navigation.splitView
    split.layoutSubtreeIfNeeded()
    split.setPosition(225, ofDividerAt: 0)
    split.layoutSubtreeIfNeeded()
    let sidebar = split.arrangedSubviews[0]
    #expect(abs(sidebar.frame.width - 225) <= 1)
    navigation.selectTool("gh")
    split.layoutSubtreeIfNeeded()
    #expect(abs(sidebar.frame.width - 225) <= 1)
    #expect(abs(github.frame.width - (github.enclosingScrollView!.contentSize.width - 56)) <= 1)
    split.setPosition(250, ofDividerAt: 0)
    split.layoutSubtreeIfNeeded()
    #expect(abs(sidebar.frame.width - 250) <= 1)
    navigation.selectPackages()
    split.layoutSubtreeIfNeeded()
    #expect(abs(sidebar.frame.width - 250) <= 1)
}

@Test @MainActor func credentialTableGrowsUntilSixRows() throws {
    final class PageScrollView: NSScrollView {
        var receivedWheel = false
        override func scrollWheel(with event: NSEvent) { receivedWheel = true }
    }
    startTestApplication()
    let accounts = CredentialAccountsTable(label: "Credentials", columns: ["Name"])
    let page = PageScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 350))
    let document = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 900))
    page.documentView = document
    let window = NSWindow(contentRect: page.frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = page
    document.addSubview(accounts)
    accounts.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
        accounts.topAnchor.constraint(equalTo: document.topAnchor),
        accounts.leadingAnchor.constraint(equalTo: document.leadingAnchor),
        accounts.trailingAnchor.constraint(equalTo: document.trailingAnchor),
    ])
    let scroll = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                     wheel1: -1, wheel2: 0, wheel3: 0))
    let wheel = try #require(NSEvent(cgEvent: scroll))
    var heights: [CGFloat] = []
    for count in 1...8 {
        accounts.update((0..<count).map { .init(id: String($0), title: String($0)) })
        document.layoutSubtreeIfNeeded()
        accounts.layoutSubtreeIfNeeded()
        let height = accounts.frame.height
        let table = accounts.table
        let lastVisible = table.rect(ofRow: min(count, 6) - 1)
        #expect(accounts.documentVisibleRect.maxY >= lastVisible.maxY)
        if count > 6 { #expect(accounts.documentVisibleRect.maxY < table.rect(ofRow: 6).maxY) }
        heights.append(height)
        #expect(accounts.hasVerticalScroller == (count > 6))
        page.receivedWheel = false
        accounts.table.scrollWheel(with: wheel)
        #expect(page.receivedWheel == (count <= 6))
    }
    #expect(heights[0] > 0 && heights[0] == heights[2])
    #expect(heights[5] - heights[2] == 3 * accounts.table.rowHeight)
    #expect(heights[5] == heights[7])
}

@Test @MainActor func gpgSectionsShareSSHPageMargins() throws {
    startTestApplication()
    let preference = "selectedNavigationPage"
    let saved = UserDefaults.standard.object(forKey: preference)
    defer { UserDefaults.standard.set(saved, forKey: preference) }
    let ssh = SSHView { nil }
    let gpg = GPGView { nil }
    let navigation = ToolNavigation(pages: [
        ("SSH Agent", "key", [ssh.view]),
        ("GPG Signing", "signature", [gpg.view]),
    ])
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 620),
        styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.contentViewController = navigation
    let setup = try #require(gpg.view.arrangedSubviews.first)
    let keys = try #require(gpg.view.arrangedSubviews.compactMap { $0 as? NSStackView }.first {
        $0.arrangedSubviews.first is NSScrollView
    })
    let table = try #require(keys.arrangedSubviews.first as? NSScrollView)
    let actions = try #require(keys.arrangedSubviews.compactMap { $0 as? NSStackView }.first)
    let execution = try #require(gpg.view.arrangedSubviews.compactMap { $0 as? NSStackView }.first {
        ($0.arrangedSubviews.first as? NSTextField)?.stringValue == "Automatic Signing"
    })
    execution.isHidden = false
    let group = try #require(execution.arrangedSubviews.last)
    #expect(setup.layer?.borderWidth == 1)
    for width in [920, 1316] {
        window.setContentSize(NSSize(width: width, height: 620))
        navigation.selectTool("ssh")
        navigation.view.layoutSubtreeIfNeeded()
        // Compare page insets independently of the split view’s restored divider.
        func margins(_ view: NSView) throws -> (left: CGFloat, right: CGFloat) {
            let document = try #require(view.enclosingScrollView?.documentView)
            let rect = view.convert(view.bounds, to: document)
            return (rect.minX - document.bounds.minX, document.bounds.maxX - rect.maxX)
        }
        let reference = try margins(ssh.view)
        navigation.selectTool("gpg")
        navigation.view.layoutSubtreeIfNeeded()
        #expect(setup.bounds.height < window.contentLayoutRect.height / 2)
        let keyActions = try #require(actions.arrangedSubviews.last as? NSSegmentedControl)
        let guidance = try #require(actions.arrangedSubviews.first?.subviews.first as? NSTextField)
        #expect(abs(guidance.alignmentRect(forFrame: guidance.frame).width - table.bounds.width / 2) <= 1)
        #expect(abs(keyActions.convert(keyActions.bounds, to: keys).maxX - table.frame.maxX) <= 1)
        #expect(abs(actions.frame.maxX - table.frame.maxX) <= 1)
        #expect(abs(table.frame.minX - keys.edgeInsets.left) <= 1)
        #expect(abs(keys.bounds.width - table.frame.maxX - keys.edgeInsets.right) <= 1)
        for section in [setup, keys, group] {
            let actual = try margins(section)
            #expect(abs(actual.left - reference.left) <= 1)
            #expect(abs(actual.right - reference.right) <= 1)
        }
    }
}

@Test @MainActor func sshKeyActionsAlignWithTableEdge() throws {
    startTestApplication()
    let ssh = SSHView { nil }
    let scroll = try #require(ssh.table.enclosingScrollView)
    let footer = try #require(ssh.view.arrangedSubviews.compactMap { $0 as? NSStackView }.first {
        $0.arrangedSubviews.contains { ($0 as? NSButton)?.title == "Copy Public Key" }
    })
    let buttons = footer.arrangedSubviews.compactMap { $0 as? NSButton }
    #expect(buttons.map(\.title) == ["Import Passphrase…", "Remove…", "Copy Public Key"])
    let lastButton = try #require(buttons.last)
    for width in [800, 1200] {
        ssh.view.setFrameSize(NSSize(width: width, height: 800))
        ssh.view.layoutSubtreeIfNeeded()
        let buttonFrame = lastButton.convert(lastButton.bounds, to: ssh.view)
        #expect(abs(buttonFrame.maxX - scroll.frame.maxX) <= 1)
    }
}

@Test @MainActor func sshExecutionControlsFollowKeySelection() throws {
    startTestApplication()
    let ssh = SSHView { nil }
    let credential = SSHAgentCredential(name: "Work", publicKey: "ssh-ed25519 AQID")
    let snapshot = SSHAgentSnapshot(configuration: .init(enabled: false, credentials: [credential]),
        socketPath: "/tmp/agent.sock", error: nil, keys: [
            SSHKeyRow(path: "/keys/personal", status: "Supported", supported: true),
            SSHKeyRow(path: "work", status: "Enrolled", credentialID: credential.id),
            SSHKeyRow(path: "/keys/id_rsa", status: "Unsupported algorithm", supported: false),
        ])
    let pendingSSH = SSHView { nil }
    pendingSSH.selectGate(credential.gateID)
    pendingSSH.update(snapshot)
    #expect(pendingSSH.table.selectedRow == 1)
    ssh.update(snapshot)
    let section = try #require(ssh.view.arrangedSubviews.compactMap { $0 as? NSStackView }.first {
        ($0.arrangedSubviews.first as? NSTextField)?.stringValue == "Execution Control (personal)"
    })
    let heading = try #require(section.arrangedSubviews.first as? NSTextField)
    let card = try #require(section.arrangedSubviews.compactMap { $0 as? NSStackView }.first)
    let content = try #require(card.arrangedSubviews.first as? NSStackView)
    let emptyTable = try #require(content.arrangedSubviews.first as? GatePolicyTable)
    #expect(ssh.table.selectedRow == 0)
    #expect(!emptyTable.isHiddenOrHasHiddenAncestor)
    ssh.table.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
    let guidance = try #require(content.arrangedSubviews.last as? NSTextField)
    #expect(!guidance.isHiddenOrHasHiddenAncestor)
    for phrase in ["Unsupported algorithm", "encrypted Ed25519 or ECDSA OpenSSH", "~/.ssh", "Import Passphrase", "ssh-keygen -t ed25519"] {
        #expect(guidance.stringValue.contains(phrase))
    }
    ssh.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    #expect(!guidance.stringValue.contains("Unsupported"))
    ssh.table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
    #expect(!section.isHidden)
    #expect(heading.stringValue == "Execution Control (work)")
    #expect(heading.accessibilityLabel() == heading.stringValue)
    #expect(emptyTable.isHidden)
    let enrolledControls = try #require(content.arrangedSubviews.last as? NSStackView)
    #expect(enrolledControls.arrangedSubviews.contains { $0 is GatePolicyTable })
    ssh.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    #expect(heading.stringValue == "Execution Control (personal)")
    #expect(enrolledControls.superview == nil)
    #expect(!emptyTable.isHiddenOrHasHiddenAncestor)
    ssh.table.deselectAll(nil)
    #expect(ssh.table.selectedRow == 0)
    #expect(!section.isHidden)
    ssh.update(.init(configuration: snapshot.configuration, socketPath: snapshot.socketPath, error: nil,
                     keys: [snapshot.keys[1]]))
    #expect(ssh.table.selectedRow == 0)
    #expect(heading.stringValue == "Execution Control (work)")
    ssh.update(.init(configuration: snapshot.configuration, socketPath: snapshot.socketPath, error: nil))
    #expect(ssh.table.selectedRow == -1)
    #expect(section.isHidden)
}

@Test @MainActor func signingKeyTableShowsOnlyStoredKeysAndTheirFingerprints() throws {
    startTestApplication()
    let page = GPGView { nil }
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 620),
        styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    let navigation = ToolNavigation(pages: [("GPG Signing", "signature", [page.view])])
    window.contentViewController = navigation
    navigation.selectTool("gpg")
    let groups = page.view.arrangedSubviews.compactMap { $0 as? NSStackView }
    let scroll = try #require(groups.compactMap { $0.arrangedSubviews.first as? NSScrollView }.first)
    let table = try #require(scroll.documentView as? NSTableView)
    let column = try #require(table.tableColumns.first { $0.title == "Fingerprint" })
    let controls = try #require(groups.flatMap { $0.arrangedSubviews }.compactMap { $0 as? NSStackView }
        .flatMap { $0.arrangedSubviews }.compactMap { $0 as? NSSegmentedControl }.first)
    var snapshot = GPGSnapshot(configuration: GPGConfiguration(), launchers: [:])
    page.present(snapshot)
    #expect(table.numberOfRows == 0)
    #expect(controls.isEnabled(forSegment: 0))
    #expect(!controls.isEnabled(forSegment: 1))
    snapshot.configuration.keyCount = 2
    snapshot.fingerprints = [1: String(repeating: "A", count: 40), 2: String(repeating: "B", count: 64)]
    page.present(snapshot)
    #expect(table.numberOfRows == 2)
    navigation.view.layoutSubtreeIfNeeded()
    let index = table.column(withIdentifier: column.identifier)
    for row in 0..<2 {
        let cell = try #require(table.view(atColumn: index, row: row, makeIfNecessary: true) as? NSTableCellView)
        let label = try #require(cell.textField)
        #expect(label.stringValue == snapshot.fingerprints[row + 1])
        cell.layoutSubtreeIfNeeded()
        let textWidth = (label.stringValue as NSString).size(withAttributes: [.font: try #require(label.font)]).width
        #expect(label.frame.width >= ceil(textWidth) + 4)
        #expect(abs(label.frame.midY - cell.bounds.midY) <= 1)
    }
    try snapshot.configuration.removeKey(1)
    snapshot.configuration.generation = UUID()
    snapshot.fingerprints[1] = nil
    page.present(snapshot)
    #expect(table.numberOfRows == 1)
    #expect(controls.isEnabled(forSegment: 1))
    let remaining = try #require(page.tableView(table, viewFor: column, row: 0) as? NSTableCellView)
    #expect(remaining.textField?.stringValue == snapshot.fingerprints[2])
}

@Test @MainActor func googleAccountRowCentersItsEmail() throws {
    startTestApplication()
    let accounts = CredentialAccountsTable(label: "Google Cloud accounts", columns: ["Account"])
    accounts.update([.init(id: "work@example.org", title: "work@example.org")])
    let table = accounts.table
    let cell = try #require(accounts.tableView(table, viewFor: table.tableColumns.first, row: 0) as? NSTableCellView)
    let label = try #require(cell.textField)
    for height in [24, 34] {
        cell.frame = NSRect(x: 0, y: 0, width: 200, height: height)
        cell.layoutSubtreeIfNeeded()
        #expect(label.frame.height < cell.bounds.height)
        #expect(abs(label.frame.midY - cell.bounds.midY) <= 0.5)
    }
}

@Test @MainActor func googleAccountSelectionUpdatesExecutionHeading() throws {
    startTestApplication()
    let gate = GitHubView(tool: "gcloud") { nil }
    let accounts = gate.accountTable
    let page = CredentialToolPage(homepage: "https://example.invalid", source: "https://example.invalid",
        protections: [], credentials: [accounts, gate.oauthAccounts], loginCommand: "gcloud auth login", execution: gate)
    accounts.selectionChanged = { [weak page] in page?.setExecutionProfile($0?.id, title: $0?.title) }
    let heading = try #require(page.arrangedSubviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == "Execution Control" })
    func refresh(_ names: [String]) {
        gate.render(ApprovalSnapshot(requests: [], credentials: names, policy: GateConfiguration(), error: nil))
    }
    refresh(["first@example.org", "second@example.org"])
    #expect(accounts.table.numberOfRows == 2)
    #expect(heading.stringValue == "Execution Control (first@example.org)")
    accounts.table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
    #expect(heading.stringValue == "Execution Control (second@example.org)")
    refresh(["second@example.org"])
    #expect(heading.accessibilityLabel() == "Execution Control (second@example.org)")
    refresh([])
    #expect(heading.stringValue == "Execution Control")
    #expect(accounts.isHidden && !gate.oauthAccounts.isHidden)
}

@Test @MainActor func cloudCredentialCardsShowSavedLoginStatus() {
    startTestApplication()
    for (tool, profiles, expected) in [
        ("az", ["AzureCloud"], "Authenticated ✓"),
        ("firebase", ["default"], "Authenticated ✓"),
        ("railway", ["default"], "Authenticated ✓"),
    ] {
        let page = GitHubView(tool: tool) { nil }
        page.render(ApprovalSnapshot(requests: [], credentials: profiles, policy: GateConfiguration(), error: nil))
        #expect(page.oauthAccounts.stringValue == expected)
        page.render(ApprovalSnapshot(requests: [], credentials: [], policy: GateConfiguration(), error: nil))
        #expect(page.oauthAccounts.stringValue == "No saved login.")
    }
}

@Test @MainActor func multiProfileCredentialsUseSelectableLabels() {
    startTestApplication()
    for (tool, ids, expected) in [
        ("hog", ["eu.posthog.com.42", "us.posthog.com.7"], ["EU · Project 42", "US · Project 7"]),
        ("supabase", ["supabase", "work"], ["Default Profile", "work"]),
        ("doctl", ["default", "prod"], ["Default Context", "prod"]),
        ("cf", ["default", "staging"], ["Default Profile", "staging"]),
        ("vercel", ["config-a", "config-b"], ["Configuration 1", "Configuration 2"]),
    ] {
        let gate = GitHubView(tool: tool) { nil }
        var selected: String?
        gate.accountTable.selectionChanged = { selected = $0?.title }
        gate.render(.init(requests: [], credentials: ids, policy: GateConfiguration(), error: nil))
        #expect(gate.accountTable.table.numberOfRows == 2)
        #expect(selected == expected[0])
        gate.accountTable.table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        #expect(selected == expected[1])
        gate.invalidate()
        #expect(selected == nil && gate.accountTable.isHidden)
    }
}

@Test @MainActor func flyCredentialStatusFollowsStoredSession() {
    startTestApplication()
    let fly = GitHubView(tool: "fly") { nil }
    for (keys, expected) in [
        (["FLY_APP_DEMO"], "demo"),
        (["FLY_APP_DEMO", "FLY_ACCESS_TOKEN"], "demo\nAuthenticated ✓"),
        ([], "No saved Fly.io login."),
    ] {
        fly.render(ApprovalSnapshot(requests: [], credentials: keys.compactMap(FlyContext.app(forKey:)),
            policy: GateConfiguration(), error: nil))
        #expect(fly.oauthAccounts.stringValue == expected)
    }
}

@Test @MainActor func packagedToolSidebarIconsLoadAsTemplates() throws {
    startTestApplication()
    let tools = CredentialTool.allCases.filter { $0.packageName != nil }
    let navigation = ToolNavigation(pages: tools.map { ($0.title, $0 == .keyring ? "key.horizontal" : "unused-fallback", []) })
    let table = NSTableView()
    for (row, tool) in tools.enumerated() {
        let cell = try #require(navigation.tableView(table, viewFor: nil, row: row) as? NSTableCellView)
        let image = try #require(cell.imageView?.image)
        #expect(image.isTemplate, "Missing sidebar mark for \(tool.title)")
    }
}

@Test @MainActor func githubHostDefaultSharesItsAccountRowAndDisclosureHistory() throws {
    startTestApplication()
    let gate = GitHubView(tool: "gh") { nil }
    let table = gate.accountTable.table
    let host = "GH_TOKEN_GITHUB_COM", login = host + "_MXCL"
    let labels = try GitHubAccount.labels("github.com:\n    user: mxcl")
    var snapshot = ApprovalSnapshot(requests: [], credentials: [host, login], policy: GateConfiguration(), error: nil)
    var selected: String?
    gate.accountTable.selectionChanged = { selected = $0?.title }
    snapshot.githubAccounts = GitHubAccountRow.inventory(keys: snapshot.credentials, accounts: labels) { $0 }
    gate.render(snapshot)
    #expect(table.numberOfRows == 2)
    snapshot.githubAccounts = GitHubAccountRow.inventory(keys: snapshot.credentials, accounts: labels) { _ in "fixture" }
    snapshot.githubTokenReturns = [host: 2, login: 3]
    let early = Date(timeIntervalSince1970: 0)
    snapshot.githubCredentials = try [host, login].map { key in
        try SecretSummary(attributes: [
            kSecAttrAccount as String: key,
            kSecAttrCreationDate as String: key == host ? early : Date.now,
            kSecAttrSynchronizable as String: key == host,
            kSecAttrAccessible as String: key == host ? kSecAttrAccessibleWhenUnlocked : kSecAttrAccessibleAfterFirstUnlock,
        ])
    }
    gate.render(snapshot)
    #expect(table.numberOfRows == 1)
    #expect(table.selectedRow == 0 && selected == "@mxcl")
    func value(_ title: String) throws -> String {
        let column = try #require(table.tableColumn(withIdentifier: .init(title)))
        let cell = try #require(gate.accountTable.tableView(table, viewFor: column, row: 0) as? NSTableCellView)
        return try #require(cell.textField).stringValue
    }
    #expect(try value("Host Default") == "github.com")
    #expect(try value("First saved").hasPrefix(early.formatted(date: .abbreviated, time: .omitted)))
    #expect(try value("Secret Exfiltrations") == "5")
    #expect(try value("iCloud Sync") == "Mixed")
    #expect(try value("Available When Locked") == "Mixed")
}

@Test @MainActor func approvalDetailsRevealMatchingRowAfterLoading() async throws {
    startTestApplication()
    let saved = UserDefaults.standard.object(forKey: "selectedNavigationPage")
    defer { UserDefaults.standard.set(saved, forKey: "selectedNavigationPage") }
    let gate = GitHubView(tool: "aws") { nil }
    defer { gate.stopRefreshing() }
    let page = CredentialToolPage(homepage: "https://example.invalid", source: "https://example.invalid",
        protections: [], credentials: [], execution: gate)
    let navigation = ToolNavigation(pages: [
        ("Packages", "shippingbox", [NSView()]), ("AWS CLI", "cloud", [page]),
    ])
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 620),
        styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.contentViewController = navigation
    window.setContentSize(NSSize(width: 920, height: 620))
    let requests = (0..<10).map { index in
        ApprovalSummary(id: UUID(), title: "Request \(index)", credential: "default",
            launcher: "Terminal", classification: "Read Only", details: "Process chain",
            remembersApproval: false, canDenyTwoMinutes: false)
    }
    navigation.selectTool("aws", requestID: requests[7].id)
    navigation.setInstalledPackages(["awscli"])
    let scroll = try #require(gate.history.enclosingScrollView)
    let document = try #require(scroll.documentView)
    navigation.view.layoutSubtreeIfNeeded()
    await Task.yield()
    let snapshot = ApprovalSnapshot(requests: requests, credentials: [], policy: GateConfiguration(), error: nil)
    gate.render(snapshot)
    func visible(_ index: Int) -> Bool {
        navigation.view.layoutSubtreeIfNeeded()
        guard let anchor = ToolNavigation.anchor(for: requests[index].id, in: document), anchor.bounds.height > 0 else { return false }
        return scroll.documentVisibleRect.contains(document.convert(anchor.bounds, from: anchor))
    }
    for _ in 0..<50 where !visible(7) { try await Task.sleep(for: .milliseconds(20)) }
    #expect(visible(7))
    #expect(!visible(0))
    navigation.selectTool("aws", requestID: requests[0].id)
    for _ in 0..<50 where !visible(0) { try await Task.sleep(for: .milliseconds(20)) }
    #expect(visible(0))
    #expect(!visible(7))
    document.scroll(.zero)
    gate.render(snapshot)
    navigation.view.layoutSubtreeIfNeeded()
    await Task.yield()
    #expect(scroll.documentVisibleRect.minY == 0)
    withExtendedLifetime(window) {}
}

@Test @MainActor func executionControlRejectsStaleLauncherRowsAfterSwitchingAWSProfiles() throws {
    startTestApplication()
    let gate = GitHubView(tool: "aws") { nil }
    defer { gate.stopRefreshing() }
    let page = CredentialToolPage(homepage: "https://example.invalid", source: "https://example.invalid",
        protections: [], credentials: [NSView()], execution: gate)
    func snapshot(_ profile: String) -> ApprovalSnapshot {
        var value = ApprovalSnapshot(requests: [], credentials: ["dev", "prod"], policy: GateConfiguration(), error: nil)
        value.selectedGate = "aws/" + profile
        value.listedLaunchers = ["editor"]
        value.launcherNames = ["editor": profile + " Editor"]
        return value
    }
    func labels(_ view: NSView) -> [String] {
        if let text = view as? NSTextField { return [text.stringValue] }
        return view.subviews.flatMap(labels)
    }
    page.setExecutionProfile("dev")
    gate.render(snapshot("dev"))
    #expect(labels(gate.policyTable).contains("dev Editor"))
    page.setExecutionProfile("prod")
    gate.render(snapshot("dev"))
    #expect(gate.policyTable.isHidden)
    #expect(!labels(gate.policyTable).contains("dev Editor"))
    gate.render(snapshot("prod"))
    #expect(!gate.policyTable.isHidden)
    #expect(labels(gate.policyTable).contains("prod Editor"))
    page.setExecutionProfile(nil)
    #expect(gate.policyTable.isHidden)
}

@Test @MainActor func vercelSelectionUsesStableIDWhenConfigurationNumbersChange() {
    startTestApplication()
    let gate = GitHubView(tool: "vercel") { nil }
    defer { gate.stopRefreshing() }
    let page = CredentialToolPage(homepage: "https://example.invalid", source: "https://example.invalid",
        protections: [], credentials: [gate.accountTable], execution: gate)
    gate.accountTable.selectionChanged = { [weak page] in page?.setExecutionProfile($0?.id, title: $0?.title) }
    gate.render(.init(requests: [], credentials: ["config-b"], policy: GateConfiguration(), error: nil))
    #expect(gate.selectedGate == "vercel/config-b")
    gate.render(.init(requests: [], credentials: ["config-a", "config-b"], policy: GateConfiguration(), error: nil))
    #expect(gate.accountTable.table.selectedRow == 1)
    #expect(gate.selectedGate == "vercel/config-b")
}

@Test @MainActor func sharedCredentialStoresExplainScope() {
    startTestApplication()
    for (tool, text) in [("az", "all accounts and tenants"), ("firebase", "all Firebase accounts")] {
        let gate = GitHubView(tool: tool) { nil }
        defer { gate.stopRefreshing() }
        #expect(gate.view.arrangedSubviews.compactMap { $0 as? NSTextField }.contains { $0.stringValue.contains(text) })
        #expect(!gate.policyTable.isHidden)
    }
}

@Test @MainActor func sidebarFitsVerifiedLaunchersWithoutAnnouncingTheShield() throws {
    startTestApplication()
    let navigation = ToolNavigation(pages: [
        ("Packages", "shippingbox", [NSView()]),
        ("Verified Launchers", "checkmark.shield", [NSView()]),
    ])
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 640),
        styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    window.contentViewController = navigation
    navigation.splitView.layoutSubtreeIfNeeded()
    let item = navigation.splitViewItems[0]
    navigation.splitView.setPosition(item.minimumThickness, ofDividerAt: 0)
    navigation.splitView.layoutSubtreeIfNeeded()
    let table = try #require((item.viewController.view as? NSScrollView)?.documentView as? NSTableView)
    let cell = try #require(table.view(atColumn: 0, row: 1, makeIfNecessary: true) as? NSTableCellView)
    cell.layoutSubtreeIfNeeded()
    let title = try #require(cell.textField)
    #expect(title.stringValue == "Verified Launchers")
    #expect(title.frame.width >= title.intrinsicContentSize.width)
    let children = try #require(cell.accessibilityChildren() as? [NSView])
    #expect(children.contains(title))
    #expect(!children.contains { $0 === cell.imageView })
}
