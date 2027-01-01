import IrnBruAuthorization
import AppKit
import SwiftUI
import IrnBruCore
import OSLog
import ServiceManagement

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, AppEvents {
    private var window: NSWindow!
    private let appUpdates = AppUpdates()
    private var appUpdateRequested = false
    private lazy var services = ServicesModel { [weak self] onError in self?.managementPeer(onError: onError) }
    private var navigation: ToolNavigation!
    private var connection: NSXPCConnection?
    private var deadline: Task<Void, Never>?
    private var requestID = UUID()
    private var starting = false
    private let launchedAt = ContinuousClock.now
    private var receivedSnapshot = false
    private var measuredFirstConnection = false
    private let status = NSTextField(wrappingLabelWithString: "Starting helper…")
    private let login = NSButton(checkboxWithTitle: "Start menu helper at login", target: nil, action: nil)
    private let flash = NSButton(checkboxWithTitle: "Flash the menu bar icon on auto-approval", target: nil, action: nil)
    private let preferBinstall = NSButton(checkboxWithTitle: "Use cargo binstall for cargo install", target: nil, action: nil)
    private let binstallNote = NSTextField(wrappingLabelWithString: "")
    private let deferMajors = NSButton(checkboxWithTitle: "Defer major upgrades for two weeks or until a patch release", target: nil, action: nil)
    private var packagesView: PackagesView!
    private var updateView: UpdateView!
    private var azView: GitHubView!
    private var vercelView: GitHubView!
    private var firebaseView: GitHubView!
    private var hogView: GitHubView!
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
    private let helperApproval = HelperApproval()
    private var approvalMonitor: Task<Void, Never>?
    private var checkedSetupAtLaunch = false
    private var helperSetupRequested = false
    private var helperSetupPresented = false
    private let log = Logger(subsystem: Identity.app, category: "lifecycle")

    static func isLoginLaunch(_ event: NSAppleEventDescriptor?) -> Bool {
        event?.eventID == kAEOpenApplication &&
            event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Users can add the full app to Login Items independently of the helper's LaunchAgent.
        if Self.isLoginLaunch(NSAppleEventManager.shared().currentAppleEvent) {
            NSApp.setActivationPolicy(.accessory)
            Task {
                do { try await LaunchAgent(appURL: Bundle.main.bundleURL).start() }
                catch { log.error("Could not start menu helper at login: \(error.localizedDescription)") }
                // An explicit open or URL request can arrive while launchctl is running.
                guard window == nil else { return }
                if helperSetupRequested || appUpdateRequested { openMainWindow() }
                else { NSApp.terminate(nil) }
            }
            return
        }
        openMainWindow()
    }

    private func openMainWindow() {
        NSApp.setActivationPolicy(.regular)
        let defaultWindowSize = NSSize(width: 1340, height: 925)
        window = NSWindow(contentRect: NSRect(origin: .zero, size: defaultWindowSize),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "IrnBru"
        window.isReleasedWhenClosed = false
        window.autorecalculatesKeyViewLoop = true
        login.target = self
        login.action = #selector(changeLogin)
        login.isEnabled = false
        flash.state = AppPreferences.flashAutomaticApprovals ? .on : .off
        flash.target = self; flash.action = #selector(changeFlash)
        let approvalSettings = NSHostingView(rootView: ApprovalSettings(peer: { [weak self] in self?.managementPeer() }))
        preferBinstall.target = self
        preferBinstall.action = #selector(changeBinstallPreference)
        binstallNote.textColor = .secondaryLabelColor
        refreshBinstallPreference()
        deferMajors.state = MajorUpgradePolicy.enabled ? .on : .off
        deferMajors.target = self
        deferMajors.action = #selector(changeMajorUpgradePreference)
        let reconnect = NSButton(title: "Reconnect / Recover Helper", target: self, action: #selector(recover))
        let note = NSTextField(wrappingLabelWithString: "Closing this window or pressing ⌘Q leaves the menu helper running. Use its menu to quit both.")
        note.textColor = .secondaryLabelColor
        githubView = GitHubView { [weak self] in
            self?.connection?.remoteObjectProxyWithErrorHandler({ @Sendable _ in }) as? EngineService
        }
        updateView = UpdateView { [weak self] in
            self?.connection?.remoteObjectProxyWithErrorHandler({ @Sendable _ in }) as? EngineService
        }
        azView = GitHubView(tool: "az") { [weak self] in self?.managementPeer() }
        vercelView = GitHubView(tool: "vercel") { [weak self] in self?.managementPeer() }
        firebaseView = GitHubView(tool: "firebase") { [weak self] in self?.managementPeer() }
        hogView = GitHubView(tool: "hog") { [weak self] in self?.managementPeer() }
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
            credentials: [githubView.accountTable, githubView.oauthAccounts, NSHostingView(rootView: GitHubAPISetting())], loginCommand: "gh auth login", execution: githubView)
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
        let hogPage = CredentialToolPage(
            homepage: "https://posthog.com/docs/cli", source: "https://github.com/irnbru-pm/hog/tree/irnbru",
            protections: ["Stores PostHog Cloud logins by region and project in the protected Keychain.", "Checks the launcher and command before releasing credentials."],
            credentials: [hogView.accountTable, hogView.oauthAccounts], loginCommand: "hog auth login", execution: hogView)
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
                             (vercelView!, vercelPage), (doctlView!, doctlPage), (hogView!, hogPage), (supabaseView!, supabasePage)] {
            gate.accountTable.selectionChanged = { [weak page] in page?.setExecutionProfile($0?.id, title: $0?.title) }
        }
        awsCredentialView.selectionChanged = { [weak awsPage] in awsPage?.setExecutionProfile($0) }

        let keyringPage = CredentialToolPage(
            homepage: "https://keyring.readthedocs.io", source: "https://github.com/irnbru-pm/keyring/tree/irnbru",
            protections: ["Stores each service and account in the helper’s Keychain.",
                          "Checks the exact entry before releasing a value to a launcher or Blessed Script."],
            credentials: [keyringCredentials.view], execution: keyringView,
            additionalToolbarItems: [keyringCredentials.addItem, keyringCredentials.refreshItem])
        keyringCredentials.selectionChanged = { [weak keyringPage] in keyringPage?.setExecutionProfile($0) }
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
            (CredentialTool.hog.title, "chart.bar", [hogPage]),
            (CredentialTool.supabase.title, "bolt", [supabasePage]),
            (CredentialTool.railway.title, "tram", [railwayPage]),
        ]
        navigation = ToolNavigation(pages: [
            ("Packages", "shippingbox", [packagesView.view]),
            ("Services", "gearshape.2", [NSHostingView(rootView: FormulaServicesView(model: services))]),
            ("Blessed Scripts", "scroll", [scriptsView.view]),
            ("HARDENED TOOLS", "", []),
        ] + hardenedTools.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending } + [
            ("INTEGRATIONS", "", []),
            ("SSH Agent", "key", [sshView.view]),
            ("GPG Signing", "signature", [gpgView.view]),
            ("SETTINGS", "", []),
            ("Verified Launchers", "checkmark.shield", [verifiedLaunchers.view]),
            ("General", "gearshape", [
                ToolLayout.section("On this Mac", [login, githubView.touchID, keychainSettings.approvalSettings, flash, approvalSettings]),
                ToolLayout.section("New credentials", [keychainSettings.view]),
                ToolLayout.section("Cargo", [preferBinstall, binstallNote]),
                ToolLayout.section("Tool updates", [updateView.defaultAuto, deferMajors]),
                ToolLayout.section("Menu bar helper", [status, reconnect, note]),
            ]),
        ])
        packagesView.navigationWindow = window
        packagesView.installedPackagesChanged = { [weak self] names in
            self?.navigation.setInstalledPackages(names)
            self?.refreshBinstallPreference()
        }
        packagesView.outdatedCountChanged = navigation.setOutdatedCount
        navigation.revealLauncher = verifiedLaunchers.reveal
        navigation.didSelectPage = { [weak self] page in
            self?.services.visible = page == "Services"
            if page == "General" { self?.refreshBinstallPreference() }
            if page == "Verified Launchers" { self?.verifiedLaunchers.refresh() }
        }
        let hasSavedSidebar = UserDefaults.standard.object(forKey: "NSSplitView Subview Frames MainSidebar") != nil
        window.contentViewController = navigation
        navigation.launcherToolbarItems = verifiedLaunchers.toolbarItems
        navigation.scriptToolbarItems = [scriptsView.openInEditorItem, scriptsView.revealInFinderItem, NSToolbarItem(itemIdentifier: .space), scriptsView.revokeItem]
        navigation.packageToolbarItems = packagesView.toolbarItems
        navigation.serviceToolbarItems = services.toolbarItems
        navigation.installToolbar(on: window)
        installMenus()
        window.minSize = NSSize(width: 920, height: 620)
        window.setContentSize(defaultWindowSize)
        window.center()
        window.setFrameAutosaveName("MainWindow")
        if !hasSavedSidebar {
            navigation.splitView.layoutSubtreeIfNeeded()
            navigation.splitView.setPosition(navigation.splitViewItems[0].minimumThickness + 0.5, ofDividerAt: 0)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        start(recover: false)
        presentOnboardingIfNeeded()
        presentHelperSetupIfNeeded()
        appUpdates.start(window: window)
        presentAppUpdateIfRequested()
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        guard window != nil, !quittingSetup else { return }
        refreshBinstallPreference()
        // Keep the pending migration until the foreground check verifies the installer.
        if !requestedCLIRefresh && !registeringInstaller { checkingInstaller = true }
        onboarding?.updateHelperStatus()
        if connection == nil { start(recover: false) }
        else {
            Task {
                do { try await refreshBundledCLIIfNeeded() }
                catch { installerRefreshFailed(error.localizedDescription) }
            }
        }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if window == nil {
            openMainWindow()
        } else {
            window.makeKeyAndOrderFront(nil)
            start(recover: false)
        }
        return true
    }
    func application(_ application: NSApplication, open urls: [URL]) {
        if urls.contains(where: InstallerRegistration.isSetupRequest) {
            helperSetupRequested = true
            presentHelperSetupIfNeeded()
        }
        if urls.contains(Identity.checkForUpdatesURL) {
            appUpdateRequested = true
            presentAppUpdateIfRequested()
        }
    }
    private func presentAppUpdateIfRequested() {
        guard appUpdateRequested, window != nil else { return }
        appUpdateRequested = false
        showMainWindow()
        appUpdates.checkForUpdates()
    }
    private func presentHelperSetupIfNeeded() {
        guard helperSetupRequested, let window, onboarding == nil, helperApproval.sheet == nil else { return }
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
        guard onboarding == nil, helperApproval.sheet == nil else { return }
        UserDefaults.standard.set(false, forKey: "onboardingDismissed")
        UserDefaults.standard.removeObject(forKey: "onboardingStep")
        presentOnboardingIfNeeded()
    }
    private func presentOnboardingIfNeeded() {
        let progress = OnboardingProgress(defaults: .standard)
        guard onboarding == nil, progress.shouldPresent || (progress.step != .finish && InstallerUpdate.service.status != .enabled) else { return }
        let wizard = Onboarding(peer: { [weak self] in self?.managementPeer() }, install: { [weak self] names, reply in
            guard let peer = self?.managementPeer(onError: { reply(nil, $0.localizedDescription) }) else {
                reply(nil, "Reconnect to the helper before migrating.")
                return
            }
            peer.migrateHomebrewPackages(names, reply: reply)
        }, enableHelper: { [weak self] in self?.enableInstaller() }, shell: .current) { [weak self] in
            guard let self else { return }
            self.onboarding = nil
            let deferMajorUpgrades = MajorUpgradePolicy.enabled
            self.deferMajors.state = deferMajorUpgrades ? .on : .off
            self.packagesView.majorUpgradePreferenceChanged(enabled: deferMajorUpgrades)
            self.flash.state = AppPreferences.flashAutomaticApprovals ? .on : .off
            self.keychainSettings.refresh()
            self.githubView.refresh()
            self.packagesView.refresh()
            self.presentHelperSetupIfNeeded()
        }
        onboarding = wizard
        wizard.setHelperChecking(checkingInstaller)
        wizard.setHelperBusy(registeringInstaller)
        wizard.updateHelperStatus()
        window.beginSheet(wizard.window) { [weak self] _ in
            if self?.quittingSetup == true { NSApp.terminate(nil) }
        }
    }
    @objc private func quitWindow() {
        guard !appUpdates.isInstalling, !InstallerUpdate.reloadingMenuHelper else { return }
        guard helperApproval.sheet != nil else { NSApp.terminate(nil); return }
        guard let peer = managementPeer(onError: { [weak self] _ in
            Task { @MainActor in self?.stopHelperAndQuit() }
        }) else { stopHelperAndQuit(); return }
        peer.confirmHelperQuit { [weak self] confirmed in
            if confirmed { Task { @MainActor in self?.stopHelperAndQuit() } }
        }
    }
    private var quittingSetup = false
    private func stopHelperAndQuit() {
        guard !quittingSetup else { return }
        quittingSetup = true
        approvalMonitor?.cancel()
        deadline?.cancel()
        // Invalidate outstanding callbacks before bootout so a disconnect cannot
        // reconnect to the service and launch it again.
        requestID = UUID()
        connection?.invalidate()
        connection = nil
        Task {
            do { try await LaunchAgent(appURL: Bundle.main.bundleURL).stop() }
            catch {
                quittingSetup = false
                helperApproval.phase = .failed(error.localizedDescription)
                return
            }
            // AppKit rejects termination while either sheet is attached.
            // End the outer sheet without marking onboarding complete.
            helperApproval.dismiss { [wizard = onboarding] in
                if let wizard, let parent = wizard.window.sheetParent {
                    parent.endSheet(wizard.window)
                } else {
                    NSApp.terminate(nil)
                }
            }
        }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        appUpdates.isInstalling || InstallerUpdate.reloadingMenuHelper ? .terminateCancel : .terminateNow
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
        app.addItem(appUpdates.menuItem)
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
        app.addItem(withTitle: "Quit IrnBru Window", action: #selector(quitWindow), keyEquivalent: "q").target = self

        let package = submenu("Package")
        package.addItem(withTitle: "Install Package…", action: #selector(installPackage), keyEquivalent: "i").target = self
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
        guard !appUpdates.isInstalling else { return false }
        return switch menuItem.action {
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
    private func refreshBinstallPreference() {
        let installed = FileManager.default.isExecutableFile(atPath: "/opt/bru/opt/cargo-binstall/bin/cargo-binstall")
        preferBinstall.isEnabled = installed
        preferBinstall.state = installed && AppPreferences.preferCargoBinstall ? .on : .off
        binstallNote.stringValue = installed
            ? "Use prebuilt releases for supported crates. Pass --locked to build from source."
            : "Run bru install cargo-binstall to enable prebuilt releases."
    }

    @objc private func changeBinstallPreference() {
        AppPreferences.preferCargoBinstall = preferBinstall.state == .on
    }

    @objc private func changeFlash() { AppPreferences.flashAutomaticApprovals = flash.state == .on }
    @objc private func changeMajorUpgradePreference() {
        MajorUpgradePolicy.enabled = deferMajors.state == .on
        packagesView.majorUpgradePreferenceChanged(enabled: deferMajors.state == .on)
    }
    @objc private func recover() { start(recover: true) }

    @objc private func showPackageReview() {
        let helperURL = LaunchAgent(appURL: Bundle.main.bundleURL).helperURL
        guard let helper = NSRunningApplication.runningApplications(withBundleIdentifier: Identity.helper).first(where: {
            !$0.isTerminated && $0.executableURL?.standardizedFileURL == helperURL.standardizedFileURL
        }) else { return }
        NSApp.yieldActivation(to: helper)
        helper.activate(from: .current, options: .activateAllWindows)
    }

    private func start(recover: Bool) {
        guard !starting, !quittingSetup else { return }
        starting = true
        status.stringValue = "Connecting to helper…"
        if connection == nil { packagesView.invalidate(message: status.stringValue) }
        login.isEnabled = false
        Task {
            defer { starting = false }
            do {
                let restartingMenu = InstallerUpdate.menuHelperNeedsRestart
                if restartingMenu {
                    let message = "Updating the menu helper. If a package review is open, finish or cancel it to continue."
                    status.stringValue = message
                    let review = NSButton(title: "Show Package Review", target: self, action: #selector(showPackageReview))
                    review.bezelStyle = .rounded
                    packagesView.invalidate(message: message, action: review)
                }
                if !registeringInstaller {
                    do { try await refreshBundledCLIIfNeeded(restartMenu: restartingMenu) }
                    catch {
                        installerRefreshFailed(error.localizedDescription)
                        if InstallerUpdate.menuHelperNeedsRestart { throw error }
                    }
                }
                try await LaunchAgent(appURL: Bundle.main.bundleURL).start(recover: recover)
                connect()
            } catch { disconnected(error.localizedDescription) }
        }
    }
    private func connect() {
        requestID = UUID()
        let id = requestID
        receivedSnapshot = false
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
        }
    }
    private func receive(_ data: Data?, error: String?) {
        deadline?.cancel()
        guard let data, let snapshot = try? EngineSnapshot.decode(data) else {
            disconnected(error ?? "Invalid engine response.")
            return
        }
        receivedSnapshot = true
        if !measuredFirstConnection {
            measuredFirstConnection = true
            log.info("Launch to first snapshot: \(String(describing: self.launchedAt.duration(to: .now)), privacy: .public)")
        }
        status.stringValue = "Engine connected · PID \(snapshot.processID)\nStarted \(snapshot.startedAt.formatted(date: .omitted, time: .standard))"
        onboarding?.updateHelperStatus()
        if !checkedSetupAtLaunch {
            checkedSetupAtLaunch = true
            if let onboarding {
                onboarding.resumeHelperSetup()
            } else if InstallerUpdate.service.status != .enabled && !helperSetupPresented {
                enableInstaller()
            }
        }
        login.state = snapshot.loginEnabled ? .on : .off
        login.isEnabled = true
        sshView.refresh(); keyringCredentials.refresh(); keyringView.refresh(); verifiedLaunchers.refresh(); keychainSettings.refresh(); awsCredentialView.refresh(); updateView.refresh(); packagesView.refresh()
    }
    private func managementPeer(onError: @escaping @Sendable (Error) -> Void = { _ in }) -> EngineService? {
        connection?.remoteObjectProxyWithErrorHandler(onError) as? EngineService
    }
    private func disconnected(_ message: String) {
        services.invalidate(message)
        let reconnect = receivedSnapshot
        receivedSnapshot = false
        sshView.invalidateAvailability()
        onboarding?.disconnected(message)
        githubView.invalidate(); awsView.invalidate(); gcloudView.invalidate(); cfView.invalidate(); azView.invalidate(); vercelView.invalidate(); firebaseView.invalidate(); hogView.invalidate(); supabaseView.invalidate(); railwayView.invalidate(); doctlView.invalidate(); flyView.invalidate()
        scriptsView.invalidate(); keyringCredentials.invalidate(); keyringView.invalidate(); verifiedLaunchers.invalidate(); keychainSettings.invalidate(); awsCredentialView.invalidate(); updateView.invalidate(); packagesView.invalidate(message: "\(message) Open General to reconnect.")
        deadline?.cancel()
        requestID = UUID()
        let previous = connection
        connection = nil
        previous?.invalidate()
        login.isEnabled = false
        status.stringValue = "Engine unavailable\n\(message)\nNo credential operations can proceed."
        if reconnect { start(recover: false) }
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
        let service = InstallerUpdate.service
        if service.status != .enabled || helperApproval.sheet != nil {
            helperApproval.present(on: onboarding?.window ?? window, cancel: { [weak self] in
                self?.approvalMonitor?.cancel()
                self?.onboarding?.cancelHelperSetup()
            }, retry: { [weak self] in self?.enableInstaller() })
        }
        if service.status == .requiresApproval {
            _ = showInstallerApproval()
            return
        }
        registeringInstaller = true
        onboarding?.setHelperBusy(true)
        packagesView.installerSetupStarted()
        Task { @MainActor in
        var registrationMessage: String?
        var registrationFailed = false
        defer {
            registeringInstaller = false
            if service.status == .enabled && InstallerUpdate.setupComplete {
                helperApproval.dismiss()
            } else if registrationFailed, let registrationMessage {
                helperApproval.phase = .failed(registrationMessage)
            }
            onboarding?.setHelperBusy(false)
            packagesView.installerSetupFinished(message: registrationMessage)
            if registrationFailed, let registrationMessage { onboarding?.helperError(registrationMessage) }
            else { onboarding?.updateHelperStatus() }
        }
        do {
            try await InstallerUpdate.ensureCurrent(enable: true, repair: true)
            if service.status == .requiresApproval {
                registrationMessage = showInstallerApproval()
            } else if service.status == .enabled {
                requestedCLIRefresh = true
                refreshLoginState()
                sshView.refresh(); keyringCredentials.refresh(); keyringView.refresh(); verifiedLaunchers.refresh(); keychainSettings.refresh(); awsCredentialView.refresh(); updateView.refresh(); packagesView.refresh()
            } else {
                registrationFailed = true
                registrationMessage = "Installer registration did not complete (status \(service.status.rawValue)). Try again."
            }
        } catch {
            // register() can create a pending approval record and still throw EPERM.
            if service.status == .requiresApproval {
                registrationMessage = showInstallerApproval()
                return
            }
            let failure = error as NSError
            registrationFailed = true
            registrationMessage = "Installer registration failed: \(failure.localizedDescription) (\(failure.domain) \(failure.code))"
        }
    }
    }
    private func refreshLoginState() {
        login.state = LaunchAgent(appURL: Bundle.main.bundleURL).loginEnabled ? .on : .off
    }
    private func showInstallerApproval() -> String {
        requestedCLIRefresh = false
        helperApproval.phase = .waiting
        approvalMonitor?.cancel()
        approvalMonitor = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, helperApproval.sheet != nil, helperApproval.phase == .waiting else { return }
                guard !checkingInstaller, !registeringInstaller else { continue }
                if InstallerUpdate.service.status == .enabled {
                    do { try await refreshBundledCLIIfNeeded() }
                    catch { installerRefreshFailed(error.localizedDescription) }
                    return
                }
            }
        }
        return "Approve IrnBru in System Settings → Login Items & Extensions."
    }
    // The launch check is scheduled before the welcome sheet is presented.
    private var checkingInstaller = true {
        didSet { onboarding?.setHelperChecking(checkingInstaller) }
    }
    private var requestedCLIRefresh = false
    private func refreshBundledCLIIfNeeded(restartMenu: Bool = false) async throws {
        guard (restartMenu || !requestedCLIRefresh), !registeringInstaller else { return }
        checkingInstaller = true
        defer { checkingInstaller = false }
        if helperApproval.sheet != nil && InstallerUpdate.service.status == .enabled {
            helperApproval.phase = .checking
        }
        let refreshPackages = try await InstallerUpdate.ensureCurrent()
        requestedCLIRefresh = InstallerUpdate.setupComplete
        if requestedCLIRefresh { helperApproval.dismiss() }
        refreshLoginState()
        onboarding?.updateHelperStatus()
        if requestedCLIRefresh { packagesView.installerVerified(changed: refreshPackages) }
    }
    private func installerRefreshFailed(_ message: String) {
        requestedCLIRefresh = false
        if InstallerUpdate.service.status == .requiresApproval {
            if helperApproval.sheet != nil { _ = showInstallerApproval() }
            return
        }
        if helperApproval.sheet != nil { helperApproval.phase = .failed(message) }
        else { onboarding?.helperError(message) }
        log.error("Could not refresh installer and bru: \(message, privacy: .public)")
    }
    nonisolated func packageInstallationProgress(_ message: String) {
        let message = String(message.prefix(4096))
        Task { @MainActor in self.onboarding?.reportMigrationProgress(message) }
    }
    nonisolated func showTool(_ tool: String, requestID: String?) {
        Task { @MainActor in
            if tool.hasPrefix("script:") {
                self.navigation.selectTool("scripts")
                self.scriptsView.select(path: String(tool.dropFirst("script:".count)))
            } else {
                let ssh = isSSHAgentGateID(tool)
                self.navigation.selectTool(ssh ? "ssh" : tool, requestID: requestID.flatMap(UUID.init(uuidString:)))
                if ssh { self.sshView.selectGate(tool) }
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
        if CommandLine.arguments.dropFirst() == ["--doctor-probe"] {
            Task { @MainActor in
                await InstallerUpdate.writeDoctorProbe()
                exit(EXIT_SUCCESS)
            }
            dispatchMain()
        }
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
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
