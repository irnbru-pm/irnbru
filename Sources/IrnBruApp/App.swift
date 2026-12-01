import IrnBruAuthorization
import AppKit
import SwiftUI
import IrnBruCore
import OSLog
import ServiceManagement

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, AppEvents {
    private var window: NSWindow!
    private var navigation: ToolNavigation!
    private var connection: NSXPCConnection?
    private var deadline: Task<Void, Never>?
    private var requestID = UUID()
    private var starting = false
    private let launchedAt = ContinuousClock.now
    private var measuredFirstConnection = false
    private let status = NSTextField(wrappingLabelWithString: "Starting helper…")
    private let login = NSButton(checkboxWithTitle: "Start menu helper at login", target: nil, action: nil)
    private let flash = NSButton(checkboxWithTitle: OnboardingSettingsView.flashTitle, target: nil, action: nil)
    private let deferMajors = NSButton(checkboxWithTitle: "Defer major upgrades for two weeks or until a patch release", target: nil, action: nil)
    private let preferVendoredBinaries = NSButton(checkboxWithTitle: "Prefer codesigned vendor’d binaries over Homebrew core when applicable", target: nil, action: nil)
    private let preferEcosystemPackageManagers = NSButton(checkboxWithTitle: "Prefer ecosystem package managers", target: nil, action: nil)
    private let packageStatus = NSTextField(wrappingLabelWithString: "GitHub CLI · Checking installation…")
    private let installButton = NSButton(title: "Install GitHub CLI", target: nil, action: nil)
    private let refreshPackageButton = NSButton(title: "Refresh", target: nil, action: nil)
    private let installerButton = NSButton(title: InstallerRegistration.currentActionTitle, target: nil, action: nil)
    private var packagesView: PackagesView!
    private var updateView: UpdateView!
    private var azView: GitHubView!
    private var vercelView: GitHubView!
    private var firebaseView: GitHubView!
    private var supabaseView: GitHubView!
    private var keyringView: GitHubView!
    private var railwayView: GitHubView!
    private var doctlView: GitHubView!
    private var flyView: GitHubView!
    private var cfView: GitHubView!
    private var gcloudView: GitHubView!
    private var awsView: GitHubView!
    private var keyringCredentials: KeyringCredentialsView!
    private var verifiedLaunchers: VerifiedLaunchersView!
    private var keychainSettings: KeychainSettingsView!
    private var awsCredentialView: AWSCredentialView!
    private var gpgView: GPGView!
    private var scriptsView: ScriptsView!
    private var sshView: SSHView!
    private var githubView: GitHubView!
    private var onboarding: Onboarding?
    private var helperSetupRequested = false
    private var helperSetupPresented = false
    private var packageBusy = false
    private var packageRequestID = UUID()
    private let log = Logger(subsystem: Identity.app, category: "lifecycle")

    func applicationDidFinishLaunching(_ notification: Notification) {
        let defaultWindowSize = NSSize(width: 1340, height: 925)
        window = NSWindow(contentRect: NSRect(origin: .zero, size: defaultWindowSize),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "IrnBru"
        window.isReleasedWhenClosed = false
        window.autorecalculatesKeyViewLoop = true
        login.target = self
        login.action = #selector(changeLogin)
        login.isEnabled = false
        UserDefaults.standard.register(defaults: ["preferVendoredBinariesWhenCodesigned": true, "preferEcosystemPackageManagers": true])
        let approvalSound = NSButton(checkboxWithTitle: "Play a sound for approval requests", target: self, action: #selector(changeApprovalSound))
        flash.state = AppPreferences.flashAutomaticApprovals ? .on : .off
        flash.target = self; flash.action = #selector(changeFlash)
        approvalSound.state = AppPreferences.playApprovalSound ? .on : .off
        let focusMenu = NSPopUpButton(frame: .zero, pullsDown: false)
        for mode in ApprovalWindowFocus.allCases {
            let title = switch mode {
            case .never: "Never make window active"
            case .activeApp: "Only if the approval came from the active app"
            case .always: "Always make approval window active"
            }
            focusMenu.addItem(withTitle: title)
            focusMenu.lastItem?.representedObject = mode.rawValue
        }
        focusMenu.selectItem(at: focusMenu.indexOfItem(withRepresentedObject: AppPreferences.approvalWindowFocus.rawValue))
        focusMenu.target = self
        focusMenu.action = #selector(changeApprovalWindowFocus)
        focusMenu.setAccessibilityLabel("Approval window focus")
        let focusRow = NSStackView(views: [NSTextField(labelWithString: "Approval window focus"), focusMenu])
        deferMajors.state = MajorUpgradePolicy.enabled ? .on : .off
        deferMajors.target = self
        deferMajors.action = #selector(changeMajorUpgradePreference)
        preferVendoredBinaries.state = UserDefaults.standard.bool(forKey: "preferVendoredBinariesWhenCodesigned") ? .on : .off
        preferVendoredBinaries.target = self
        preferVendoredBinaries.action = #selector(changePreferVendoredBinaries)
        preferEcosystemPackageManagers.state = UserDefaults.standard.bool(forKey: "preferEcosystemPackageManagers") ? .on : .off
        preferEcosystemPackageManagers.target = self
        preferEcosystemPackageManagers.action = #selector(changePreferEcosystemPackageManagers)
        let ecosystemNote = NSTextField(wrappingLabelWithString: "Use rustup for Rust toolchains, uv for Python versions, and npm for Node packages instead of Homebrew where supported.")
        ecosystemNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        ecosystemNote.textColor = .secondaryLabelColor
        let reconnect = NSButton(title: "Reconnect / Recover Helper", target: self, action: #selector(recover))
        let note = NSTextField(wrappingLabelWithString: "Closing this window or pressing ⌘Q leaves the menu helper running. Use its menu to quit both.")
        note.textColor = .secondaryLabelColor
        installButton.target = self; installButton.action = #selector(installGH)
        installButton.isEnabled = false
        refreshPackageButton.target = self; refreshPackageButton.action = #selector(refreshGH)
        installerButton.target = self; installerButton.action = #selector(enableInstaller)
        githubView = GitHubView { [weak self] in
            self?.connection?.remoteObjectProxyWithErrorHandler({ @Sendable _ in }) as? EngineService
        }
        updateView = UpdateView { [weak self] in
            self?.connection?.remoteObjectProxyWithErrorHandler({ @Sendable _ in }) as? EngineService
        }
        azView = GitHubView(tool: "az") { [weak self] in self?.managementPeer() }
        vercelView = GitHubView(tool: "vercel") { [weak self] in self?.managementPeer() }
        firebaseView = GitHubView(tool: "firebase") { [weak self] in self?.managementPeer() }
        supabaseView = GitHubView(tool: "supabase") { [weak self] in self?.managementPeer() }
        keyringView = GitHubView(tool: "keyring") { [weak self] in self?.managementPeer() }
        railwayView = GitHubView(tool: "railway") { [weak self] in self?.managementPeer() }
        doctlView = GitHubView(tool: "doctl") { [weak self] in self?.managementPeer() }
        flyView = GitHubView(tool: "fly") { [weak self] in self?.managementPeer() }
        cfView = GitHubView(tool: "cf") { [weak self] in self?.managementPeer() }
        gcloudView = GitHubView(tool: "gcloud") { [weak self] in self?.managementPeer() }
        awsView = GitHubView(tool: "aws") { [weak self] in self?.managementPeer() }
        keyringCredentials = KeyringCredentialsView { [weak self] in self?.managementPeer() }
        verifiedLaunchers = VerifiedLaunchersView { [weak self] in self?.managementPeer() }
        keychainSettings = KeychainSettingsView { [weak self] in self?.managementPeer() }
        awsCredentialView = AWSCredentialView { [weak self] in self?.managementPeer() }
        gpgView = GPGView { [weak self] in self?.managementPeer() }
        scriptsView = ScriptsView { [weak self] in self?.managementPeer() }
        packagesView = PackagesView(peer: { [weak self] in self?.managementPeer() }, enableInstaller: { [weak self] in self?.enableInstaller() })
        sshView = SSHView { [weak self] in self?.managementPeer() }
        // Keep the existing owners and callbacks while presenting machine-wide controls once.
        githubView.view.removeArrangedSubview(githubView.touchID); githubView.touchID.removeFromSuperview()
        updateView.view.removeArrangedSubview(updateView.defaultAuto); updateView.defaultAuto.removeFromSuperview()
        let githubPage = CredentialToolPage(
            homepage: "https://cli.github.com", source: "https://github.com/irnbru-pm/gh-cli",
            previewPage: URL(string: "https://github.com/"),
            protections: ["Stores GitHub tokens in protected Keychain custody.", "Authorizes credential use by Verified Launcher and operation.", "Requires separate permission to reveal tokens."],
            credentials: [githubView.accountTable, githubView.oauthAccounts], loginCommand: "gh auth login", execution: githubView)
        let awsPage = CredentialToolPage(
            homepage: "https://aws.amazon.com/", source: "https://github.com/aws/aws-cli",
            previewImage: Bundle.module.url(forResource: "AWSPreview", withExtension: "jpg"),
            protections: ["Stores AWS access keys in protected Keychain custody.", "Authorizes credential use by Verified Launcher and operation.", "Supplies short-lived STS credentials, with MFA and role support."],
            signInOptions: NSHostingView(rootView: AWSSignInOptions()),
            credentials: [awsCredentialView.view], execution: awsView,
            additionalToolbarItems: [awsCredentialView.refreshItem])
        let gcloudPage = CredentialToolPage(
            homepage: "https://cloud.google.com/sdk/gcloud", source: "https://github.com/irnbru-pm/gcloud",
            protections: ["Stores Google user OAuth credentials in protected Keychain custody.", "Authorizes credential use by Verified Launcher and operation."],
            credentials: [gcloudView.accountTable, gcloudView.oauthAccounts], loginCommand: "gcloud auth login", execution: gcloudView)
        let azPage = CredentialToolPage(
            homepage: "https://azure.microsoft.com/", source: "https://github.com/irnbru-pm/azure-cli/tree/irnbru",
            previewImage: Bundle.module.url(forResource: "AzurePreview", withExtension: "jpg"),
            protections: ["Stores the Azure public-cloud user session in protected Keychain custody.", "Authorizes credential use by Verified Launcher and operation."],
            credentials: [azView.oauthAccounts], loginCommand: "az login", execution: azView)
        let vercelPage = CredentialToolPage(
            homepage: "https://vercel.com", source: "https://github.com/irnbru-pm/vercel/tree/irnbru",
            previewImage: Bundle.module.url(forResource: "VercelPreview", withExtension: "jpg"),
            protections: ["Stores Vercel access and refresh tokens in the protected Keychain.", "Checks the launcher and command before releasing credentials."],
            credentials: [vercelView.accountTable, vercelView.oauthAccounts], loginCommand: "vercel login", execution: vercelView)
        let firebasePage = CredentialToolPage(
            homepage: "https://firebase.google.com/docs/cli", source: "https://github.com/irnbru-pm/firebase-tools/tree/irnbru",
            previewImage: Bundle.module.url(forResource: "FirebasePreview", withExtension: "jpg"),
            protections: ["Stores Google accounts used by Firebase in the protected Keychain.", "Checks the launcher and command before releasing credentials."],
            credentials: [firebaseView.oauthAccounts], loginCommand: "firebase login", execution: firebaseView)
        let supabasePage = CredentialToolPage(
            homepage: "https://supabase.com/docs/reference/cli", source: "https://github.com/irnbru-pm/supabase-cli/tree/irnbru",
            previewImage: Bundle.module.url(forResource: "SupabasePreview", withExtension: "jpg"),
            protections: ["Stores Supabase profile access tokens in the protected Keychain.", "Checks the launcher and command before releasing credentials."],
            credentials: [supabaseView.accountTable, supabaseView.oauthAccounts], loginCommand: "supabase login", execution: supabaseView)
        let railwayPage = CredentialToolPage(
            homepage: "https://docs.railway.com/cli", source: "https://github.com/irnbru-pm/railway-cli/tree/irnbru",
            previewImage: Bundle.module.url(forResource: "RailwayPreview", withExtension: "jpg"),
            protections: ["Stores Railway OAuth sessions in the protected Keychain.", "Checks the launcher and command before releasing credentials."],
            credentials: [railwayView.oauthAccounts], loginCommand: "railway login", execution: railwayView)
        let doctlPage = CredentialToolPage(
            homepage: "https://docs.digitalocean.com/reference/doctl/", source: "https://github.com/irnbru-pm/doctl/tree/irnbru",
            previewImage: Bundle.module.url(forResource: "DigitalOceanPreview", withExtension: "jpg"),
            protections: ["Stores the DigitalOcean context in protected Keychain custody.", "Authorizes credential use by Verified Launcher and operation."],
            credentials: [doctlView.accountTable, doctlView.oauthAccounts], loginCommand: "doctl auth login", execution: doctlView)
        let flyPage = CredentialToolPage(
            homepage: "https://fly.io/", source: "https://github.com/irnbru-pm/flyctl/tree/irnbru",
            previewImage: Bundle.module.url(forResource: "FlyPreview", withExtension: "jpg"),
            protections: ["Stores the flyctl login in Keychain.", "Authorizes session access by Verified Launcher."],
            credentials: [flyView.oauthAccounts], loginCommand: "flyctl auth login", execution: flyView)
        let cfPage = CredentialToolPage(
            homepage: "https://www.cloudflare.com/", source: "https://github.com/irnbru-pm/cf/tree/irnbru",
            previewImage: Bundle.module.url(forResource: "CloudflarePreview", withExtension: "jpg"),
            protections: ["Stores Cloudflare OAuth profiles in protected Keychain custody.", "Authorizes credential use by Verified Launcher and operation."],
            credentials: [cfView.accountTable, cfView.oauthAccounts], loginCommand: "cf auth login", execution: cfView)
        for (gate, page) in [(githubView!, githubPage), (gcloudView!, gcloudPage), (cfView!, cfPage),
                             (vercelView!, vercelPage), (doctlView!, doctlPage), (supabaseView!, supabasePage)] {
            gate.accountTable.selectionChanged = { [weak page] in page?.setExecutionProfile($0) }
        }
        awsCredentialView.selectionChanged = { [weak awsPage] in awsPage?.setExecutionProfile($0) }

        let keyringPage = CredentialToolPage(
            homepage: "https://keyring.readthedocs.io", source: "https://github.com/irnbru-pm/keyring/tree/irnbru",
            protections: ["Stores each service and account in the helper’s Keychain.",
                          "Checks the exact entry before releasing a value to a launcher or Irn Script."],
            credentials: [keyringCredentials.view], execution: keyringView,
            additionalToolbarItems: [keyringCredentials.addItem, keyringCredentials.refreshItem])
        let hardenedTools: [(title: String, symbol: String, views: [NSView])] = [
            (CredentialTool.keyring.title, "key.horizontal", [keyringPage]),
            (CredentialTool.gh.title, "terminal", [githubPage]),
            (CredentialTool.aws.title, "cloud", [awsPage]),
            (CredentialTool.az.title, "cloud", [azPage]),
            (CredentialTool.doctl.title, "cloud", [doctlPage]),
            (CredentialTool.fly.title, "paperplane", [flyPage]),
            (CredentialTool.cf.title, "cloud", [cfPage]),
            (CredentialTool.gcloud.title, "cloud", [gcloudPage]),
            (CredentialTool.vercel.title, "triangle", [vercelPage]),
            (CredentialTool.firebase.title, "flame", [firebasePage]),
            (CredentialTool.supabase.title, "bolt", [supabasePage]),
            (CredentialTool.railway.title, "tram", [railwayPage]),
        ]
        navigation = ToolNavigation(pages: [
            ("Packages", "shippingbox", [packagesView.view]),
            ("Irn Scripts", "scroll", [scriptsView.view]),
            ("HARDENED TOOLS", "", []),
        ] + hardenedTools.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending } + [
            ("INTEGRATIONS", "", []),
            ("SSH Agent", "key", [sshView.view]),
            ("GPG Signing", "signature", [gpgView.view]),
            ("SETTINGS", "", []),
            ("Verified Launchers", "checkmark.shield", [verifiedLaunchers.view]),
            ("General", "gearshape", [ToolLayout.section("On this Mac", [login, githubView.touchID, keychainSettings.remember, flash, approvalSound, focusRow, preferVendoredBinaries, preferEcosystemPackageManagers, ecosystemNote]), ToolLayout.section("New credentials", [keychainSettings.view]), ToolLayout.section("Tool updates", [updateView.defaultAuto, deferMajors]), ToolLayout.section("Menu bar helper", [status, reconnect, note]), ToolLayout.section("Installer", [installerButton, packageStatus])]),
        ])
        packagesView.navigationWindow = window
        packagesView.installedPackagesChanged = navigation.setInstalledPackages
        packagesView.outdatedCountChanged = navigation.setOutdatedCount
        navigation.revealLauncher = verifiedLaunchers.reveal
        navigation.didSelectPage = { [weak self] page in
            if page == "Verified Launchers" { self?.verifiedLaunchers.refresh() }
        }
        let hasSavedSidebar = UserDefaults.standard.object(forKey: "NSSplitView Subview Frames MainSidebar") != nil
        window.contentViewController = navigation
        navigation.launcherToolbarItems = verifiedLaunchers.toolbarItems
        navigation.packageToolbarItems = packagesView.toolbarItems
        navigation.installToolbar(on: window)
        installMenus()
        window.minSize = NSSize(width: 920, height: 620)
        window.setContentSize(defaultWindowSize)
        window.center()
        window.setFrameAutosaveName("MainWindow")
        if !hasSavedSidebar {
            navigation.splitView.layoutSubtreeIfNeeded()
            navigation.splitView.setPosition(180.5, ofDividerAt: 0)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        refreshBundledCLIIfEnabled()
        start(recover: false)
        presentOnboardingIfNeeded()
        presentHelperSetupIfNeeded()
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        refreshBundledCLIIfEnabled()
        guard let onboarding else { return }
        onboarding.updateHelperStatus("")
        if connection == nil { start(recover: false) }
        else { onboarding.connected() }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        window.makeKeyAndOrderFront(nil)
        start(recover: false)
        return true
    }
    func application(_ application: NSApplication, open urls: [URL]) {
        guard urls.contains(where: InstallerRegistration.isSetupRequest) else { return }
        helperSetupRequested = true
        presentHelperSetupIfNeeded()
    }
    private func presentHelperSetupIfNeeded() {
        guard helperSetupRequested, let window, onboarding == nil else { return }
        helperSetupRequested = false
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        guard !helperSetupPresented, !registeringInstaller else { return }
        helperSetupPresented = true
        let status = SMAppService.daemon(plistName: "dev.mxcl.irnbru.bru-installer.plist").status
        let alert = InstallerRegistration.setupAlert(status: status)
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            self.helperSetupPresented = false
            guard response == .alertFirstButtonReturn else { return }
            self.enableInstaller()
        }
    }
    @objc private func showOnboarding() {
        guard onboarding == nil else { return }
        UserDefaults.standard.set(false, forKey: "onboardingDismissed")
        UserDefaults.standard.removeObject(forKey: "onboardingStep")
        UserDefaults.standard.removeObject(forKey: "onboardingSelectedTools")
        UserDefaults.standard.removeObject(forKey: "onboardingProtectedCommands")
        presentOnboardingIfNeeded()
    }
    private func presentOnboardingIfNeeded() {
        guard onboarding == nil, OnboardingProgress(defaults: .standard).shouldPresent else { return }
        let wizard = Onboarding(peer: { [weak self] in self?.managementPeer() }, enableHelper: { [weak self] in self?.enableInstaller() }) { [weak self] in
            guard let self else { return }
            self.onboarding = nil
            let deferMajorUpgrades = MajorUpgradePolicy.enabled
            self.deferMajors.state = deferMajorUpgrades ? .on : .off
            self.packagesView.majorUpgradePreferenceChanged(enabled: deferMajorUpgrades)
            self.preferEcosystemPackageManagers.state = UserDefaults.standard.bool(forKey: "preferEcosystemPackageManagers") ? .on : .off
            self.flash.state = AppPreferences.flashAutomaticApprovals ? .on : .off
            self.keychainSettings.refresh()
            self.packagesView.refresh()
            self.presentHelperSetupIfNeeded()
        }
        onboarding = wizard
        wizard.updateHelperStatus(connection == nil ? "Connect to the menu helper to continue setup." : status.stringValue)
        window.beginSheet(wizard.window)
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        InstallerUpdate.reloadingMenuHelper ? .terminateCancel : .terminateNow
    }
    func applicationWillTerminate(_ notification: Notification) {
        deadline?.cancel()
        connection?.invalidate()
    }
    private func installMenus() {
        let menu = NSMenu()
        func submenu(_ title: String) -> NSMenu {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let child = NSMenu(title: title)
            item.submenu = child; menu.addItem(item)
            return child
        }
        let app = submenu("IrnBru")
        app.addItem(withTitle: "About IrnBru", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
        app.addItem(.separator())
        let services = NSMenu(title: "Services")
        app.addItem(withTitle: "Services", action: nil, keyEquivalent: "").submenu = services
        NSApp.servicesMenu = services
        app.addItem(.separator())
        app.addItem(withTitle: "Hide IrnBru", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = app.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        app.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Quit IrnBru Window", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let package = submenu("Package")
        package.addItem(withTitle: "Install Package…", action: #selector(installPackage), keyEquivalent: "").target = self
        package.addItem(withTitle: "Upgrade Outdated Packages…", action: #selector(upgradeOutdatedPackages), keyEquivalent: "").target = self
        package.addItem(.separator())
        package.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        let edit = submenu("Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let deselect = edit.addItem(withTitle: "Deselect All", action: #selector(deselectPackages), keyEquivalent: "a")
        deselect.keyEquivalentModifierMask = [.option, .command]
        deselect.target = self

        let view = submenu("View")
        let sidebar = view.addItem(withTitle: "Toggle Sidebar", action: #selector(NSSplitViewController.toggleSidebar(_:)), keyEquivalent: "s")
        sidebar.keyEquivalentModifierMask = [.command, .control]; sidebar.target = navigation
        view.addItem(.separator())
        let fullScreen = view.addItem(withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fullScreen.keyEquivalentModifierMask = [.command, .control]

        let windows = submenu("Window")
        windows.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windows.addItem(.separator())
        windows.addItem(withTitle: "Show IrnBru", action: #selector(showMainWindow), keyEquivalent: "0").target = self
        windows.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        NSApp.windowsMenu = windows

        let help = submenu("Help")
        help.addItem(withTitle: "Show Onboarding Wizard", action: #selector(showOnboarding), keyEquivalent: "").target = self
        help.addItem(withTitle: "IrnBru Help", action: #selector(showHelp), keyEquivalent: "?").target = self
        help.addItem(withTitle: "Report an Issue…", action: #selector(reportIssue), keyEquivalent: "").target = self
        NSApp.helpMenu = help
        NSApp.mainMenu = menu
    }
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(deselectPackages): NSApp.keyWindow?.firstResponder === packagesView.table && packagesView.table.numberOfSelectedRows > 0
        case #selector(installPackage): window.attachedSheet == nil && packagesView.canChangePackages
        case #selector(upgradeOutdatedPackages): window.attachedSheet == nil && packagesView.canUpgradeOutdatedPackages
        default: true
        }
    }
    @objc private func deselectPackages() {
        packagesView.table.deselectAll(nil)
    }
    @objc private func installPackage() {
        showPackages()
        packagesView.showInstall()
    }
    @objc private func upgradeOutdatedPackages() {
        showPackages()
        packagesView.upgradeOutdatedPackages()
    }
    private func showPackages() {
        navigation.selectPackages()
        showMainWindow()
    }
    @objc private func showMainWindow() { window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true) }
    @objc private func showHelp() { NSWorkspace.shared.open(URL(string: "https://github.com/irnbru-pm/irnbru#readme")!) }
    @objc private func reportIssue() { NSWorkspace.shared.open(URL(string: "https://github.com/irnbru-pm/irnbru/issues")!) }

    @objc private func showSettings() { navigation.selectGeneral(); window.makeKeyAndOrderFront(nil) }
    @objc private func changeFlash() { AppPreferences.flashAutomaticApprovals = flash.state == .on }
    @objc private func changeApprovalSound(_ sender: NSButton) {
        AppPreferences.playApprovalSound = sender.state == .on
    }
    @objc private func changeApprovalWindowFocus(_ sender: NSPopUpButton) {
        guard let value = sender.selectedItem?.representedObject as? String,
              let mode = ApprovalWindowFocus(rawValue: value) else { return }
        AppPreferences.approvalWindowFocus = mode
    }
    @objc private func changeMajorUpgradePreference() {
        MajorUpgradePolicy.enabled = deferMajors.state == .on
        packagesView.majorUpgradePreferenceChanged(enabled: deferMajors.state == .on)
    }
    @objc private func changePreferVendoredBinaries() {
        UserDefaults.standard.set(preferVendoredBinaries.state == .on, forKey: "preferVendoredBinariesWhenCodesigned")
    }
    @objc private func changePreferEcosystemPackageManagers() {
        UserDefaults.standard.set(preferEcosystemPackageManagers.state == .on, forKey: "preferEcosystemPackageManagers")
    }
    @objc private func recover() { start(recover: true) }

    private func start(recover: Bool) {
        guard !starting else { return }
        starting = true
        status.stringValue = "Connecting to helper…"
        login.isEnabled = false
        Task {
            defer { starting = false }
            do {
                if InstallerUpdate.menuHelperNeedsRestart {
                    try await InstallerUpdate.ensureCurrent()
                }
                try await LaunchAgent(appURL: Bundle.main.bundleURL).start(recover: recover)
                connect()
            } catch { disconnected(error.localizedDescription) }
        }
    }
    private func connect() {
        requestID = UUID()
        let id = requestID
        connection?.invalidate()
        let peer = NSXPCConnection(machServiceName: Identity.service)
        peer.setCodeSigningRequirement(Identity.requirement(for: Identity.helper))
        peer.remoteObjectInterface = NSXPCInterface(with: EngineService.self)
        peer.exportedInterface = NSXPCInterface(with: AppEvents.self)
        peer.exportedObject = self
        peer.invalidationHandler = { [weak self] in
            Task { @MainActor in
                guard self?.requestID == id else { return }
                self?.disconnected("Helper disconnected. Reconnect to try again.")
            }
        }
        peer.interruptionHandler = peer.invalidationHandler
        connection = peer
        peer.activate()
        armDeadline(id: id)
        let start = ContinuousClock.now
        (peer.remoteObjectProxyWithErrorHandler { @Sendable [weak self] error in
            let message = error.localizedDescription
            Task { @MainActor in
                guard self?.requestID == id else { return }
                self?.disconnected(message)
            }
        } as? EngineService)?.snapshot(version: EngineSnapshot.protocolVersion) { [weak self] data, error in
            Task { @MainActor in
                guard let self, self.requestID == id else { return }
                self.receive(data, error: error)
                self.log.info("Snapshot round trip: \(String(describing: start.duration(to: .now)), privacy: .public)")
            }
        }
    }
    private func armDeadline(id: UUID) {
        deadline?.cancel()
        deadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard let self, self.requestID == id else { return }
            self.disconnected("Helper did not respond. Reconnect to try again.")
            self.connection?.invalidate()
        }
    }
    private func receive(_ data: Data?, error: String?) {
        deadline?.cancel()
        guard let data, let snapshot = try? EngineSnapshot.decode(data) else {
            disconnected(error ?? "Invalid engine response.")
            return
        }
        if !measuredFirstConnection {
            measuredFirstConnection = true
            log.info("Launch to first snapshot: \(String(describing: self.launchedAt.duration(to: .now)), privacy: .public)")
        }
        status.stringValue = "Engine connected · PID \(snapshot.processID)\nStarted \(snapshot.startedAt.formatted(date: .omitted, time: .standard))"
        onboarding?.updateHelperStatus(status.stringValue)
        onboarding?.connected()
        login.state = snapshot.loginEnabled ? .on : .off
        login.isEnabled = true
        if !packageBusy { refreshGH() }
        sshView.refresh(); keyringCredentials.refresh(); keyringView.refresh(); verifiedLaunchers.refresh(); keychainSettings.refresh(); awsCredentialView.refresh(); updateView.refresh(); packagesView.refresh()
    }
    private func managementPeer() -> EngineService? {
        connection?.remoteObjectProxyWithErrorHandler { @Sendable _ in } as? EngineService
    }
    private func disconnected(_ message: String) {
        sshView.invalidateAvailability()
        onboarding?.disconnected(message)
        githubView.invalidate(); awsView.invalidate(); gcloudView.invalidate(); cfView.invalidate(); azView.invalidate(); vercelView.invalidate(); firebaseView.invalidate(); supabaseView.invalidate(); railwayView.invalidate(); doctlView.invalidate(); flyView.invalidate()
        scriptsView.invalidate(); keyringCredentials.invalidate(); keyringView.invalidate(); verifiedLaunchers.invalidate(); keychainSettings.invalidate(); awsCredentialView.invalidate(); updateView.invalidate(); packagesView.invalidate()
        deadline?.cancel()
        requestID = UUID()
        packageBusy = false
        let previous = connection
        connection = nil
        previous?.invalidate()
        login.isEnabled = false
        installButton.isEnabled = false
        refreshPackageButton.isEnabled = false
        status.stringValue = "Engine unavailable\n\(message)\nNo credential operations can proceed."
    }
    @objc private func changeLogin() {
        guard let connection else { return }
        login.isEnabled = false
        let id = requestID
        armDeadline(id: id)
        (connection.remoteObjectProxyWithErrorHandler { @Sendable [weak self] error in
            let message = error.localizedDescription
            Task { @MainActor in
                guard self?.requestID == id else { return }
                self?.disconnected(message)
            }
        } as? EngineService)?.setLoginEnabled(login.state == .on, version: EngineSnapshot.protocolVersion) { [weak self] data, error in
            Task { @MainActor in
                guard self?.requestID == id else { return }
                self?.receive(data, error: error)
            }
        }
    }
    private var registeringInstaller = false
    @objc private func enableInstaller() {
        guard !registeringInstaller else { return }
        registeringInstaller = true
        onboarding?.setHelperBusy(true)
        installerButton.isEnabled = false
        packagesView.installerSetupStarted()
        let service = SMAppService.daemon(plistName: "dev.mxcl.irnbru.bru-installer.plist")
        packageRequestID = UUID()
        packageBusy = false
        refreshPackageButton.isEnabled = true
        installButton.isEnabled = false
        packageStatus.stringValue = InstallerRegistration.currentActionTitle.hasPrefix("Repair") ? "Repairing privileged helper…" : "Enabling privileged helper…"
        Task { @MainActor in
        var registrationMessage: String?
        var registrationFailed = false
        defer {
            registeringInstaller = false; installerButton.isEnabled = true
            onboarding?.setHelperBusy(false)
            installerButton.title = InstallerRegistration.currentActionTitle
            packagesView.installerSetupFinished(message: registrationMessage)
            if registrationFailed, let registrationMessage { onboarding?.helperError(registrationMessage) }
            else { onboarding?.updateHelperStatus(registrationMessage ?? "Installer enabled. You can continue setup.") }
            onboarding?.connected()
        }
        do {
            try await InstallerUpdate.ensureCurrent(enable: true, repair: true)
            if service.status == .requiresApproval {
                showInstallerApproval()
                registrationMessage = packageStatus.stringValue
            } else if service.status == .enabled {
                requestedCLIRefresh = true
                refreshGH()
                sshView.refresh(); keyringCredentials.refresh(); keyringView.refresh(); verifiedLaunchers.refresh(); keychainSettings.refresh(); awsCredentialView.refresh(); updateView.refresh(); packagesView.refresh()
            } else {
                registrationFailed = true
                packageStatus.stringValue = "Installer registration did not complete (status \(service.status.rawValue)). Try again."
                registrationMessage = packageStatus.stringValue
            }
        } catch {
            // register() can create a pending approval record and still throw EPERM.
            if service.status == .requiresApproval {
                showInstallerApproval()
                registrationMessage = packageStatus.stringValue
                return
            }
            let failure = error as NSError
            registrationFailed = true
            packageStatus.stringValue = "Installer registration failed: \(failure.localizedDescription) (\(failure.domain) \(failure.code))"
            registrationMessage = packageStatus.stringValue
        }
    }
    }
    private func showInstallerApproval() {
        packageStatus.stringValue = "Approve the IrnBru installer in System Settings, then click Refresh."
        SMAppService.openSystemSettingsLoginItems()
    }
    private var requestedCLIRefresh = false
    private func refreshBundledCLIIfEnabled() {
        guard !requestedCLIRefresh, !registeringInstaller else { return }
        requestedCLIRefresh = true
        Task {
            do {
                try await InstallerUpdate.ensureCurrent()
                requestedCLIRefresh = InstallerUpdate.setupComplete
                onboarding?.updateHelperStatus("")
                if connection != nil { refreshGH(); packagesView.refresh() }
            } catch { installerRefreshFailed(error.localizedDescription) }
        }
    }
    private func installerRefreshFailed(_ message: String) {
        requestedCLIRefresh = false
        packageStatus.stringValue = message
        onboarding?.helperError(message)
        log.error("Could not refresh installer and bru: \(message, privacy: .public)")
    }
    @objc private func refreshGH() { packageOperation(install: false) }
    @objc private func installGH() { packageOperation(install: true) }
    private func packageOperation(install: Bool) {
        guard !packageBusy, let connection else { return }
        packageBusy = true
        installButton.isEnabled = false
        refreshPackageButton.isEnabled = false
        packageStatus.stringValue = install ? "Installing verified GitHub CLI…" : "Checking installation…"
        let id = requestID
        let packageID = UUID()
        packageRequestID = packageID
        let finish: @Sendable (String?, String?) -> Void = { [weak self] result, error in
            Task { @MainActor in
                guard let self else { return }
                guard self.requestID == id, self.packageRequestID == packageID else { return }
                self.packageBusy = false
                self.packageStatus.stringValue = error ?? "GitHub CLI · \(result ?? "Unknown status")"
                self.installButton.isEnabled = error == nil && result == "Not installed"
                self.installButton.isHidden = error == nil && result != "Not installed"
                self.installerButton.isHidden = error == nil
                self.refreshPackageButton.isEnabled = true
            }
        }
        guard let proxy = connection.remoteObjectProxyWithErrorHandler({ @Sendable error in finish(nil, error.localizedDescription) }) as? EngineService else {
            finish(nil, "Engine unavailable."); return
        }
        if install { proxy.installGH(reply: finish) } else { proxy.ghStatus(reply: finish) }
    }
    nonisolated func packageInstallationProgress(_ message: String) {
        let message = String(message.prefix(4096))
        Task { @MainActor in self.onboarding?.reportMigrationProgress(message) }
    }
    nonisolated func showTool(_ tool: String) {
        Task { @MainActor in
            if tool.hasPrefix("script:") {
                self.navigation.selectTool("scripts")
                self.scriptsView.select(path: String(tool.dropFirst("script:".count)))
            } else {
                self.navigation.selectTool(tool)
            }
            self.window.makeKeyAndOrderFront(nil)
        }
    }
    nonisolated func helperWillQuit(reply: @escaping @Sendable () -> Void) {
        Task { @MainActor in
            reply()
            if !InstallerUpdate.reloadingMenuHelper { NSApp.terminate(nil) }
        }
    }
}

@main enum AppMain {
    static func main() {
        if CommandLine.arguments.dropFirst() == ["--refresh-installed-helper"] {
            Task { @MainActor in
                let service = SMAppService.daemon(plistName: "dev.mxcl.irnbru.bru-installer.plist")
                do {
                    try await InstallerUpdate.ensureCurrent(enable: true, repair: true)
                    guard service.status == .enabled else { throw CocoaError(.executableNotLoadable) }
                    exit(EXIT_SUCCESS)
                } catch {
                    if service.status == .requiresApproval {
                        FileHandle.standardError.write(Data("Approve IrnBru in System Settings > Login Items & Extensions.\n".utf8))
                        SMAppService.openSystemSettingsLoginItems()
                    } else {
                        FileHandle.standardError.write(Data("Helper registration failed: \(error.localizedDescription). Open IrnBru to repair the helper.\n".utf8))
                    }
                    exit(EXIT_FAILURE)
                }
            }
            dispatchMain()
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
