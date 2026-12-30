import AppKitTestSupport
import AppKit
import SwiftUI
import Foundation
@testable import IrnBruAuthorization
import IrnBruInstallation
import Testing
@testable import IrnBruApp

private func offlineInstall(_ names: String, reply: @escaping Onboarding.InstallReply) {
    reply(nil, "Helper unavailable.")
}

@Test func onboardingReturnsUntilExplicitlyDismissed() throws {
    let suite = "onboarding-tests-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let progress = OnboardingProgress(defaults: defaults)
    #expect(progress.shouldPresent)
    #expect(progress.step == .welcome)
    progress.choices = SetupChoices(.paranoid)
    progress.step = .homebrew
    let reopened = OnboardingProgress(defaults: defaults)
    #expect(reopened.shouldPresent)
    #expect(reopened.step == .homebrew)
    #expect(reopened.choices.preset == .paranoid)
    reopened.dismiss()
    #expect(!OnboardingProgress(defaults: defaults).shouldPresent)
    #expect(OnboardingProgress.steps(hasTools: false) == [.welcome, .paranoia, .homebrew, .finish])
    #expect(OnboardingProgress.steps(hasTools: true) == OnboardingProgress.Step.allCases)
}

@Test func onboardingSilentlyLeavesAutomicVaultWithHomebrew() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    func scan() -> OnboardingDiscovery { .scan(prefixes: [root.path], paths: []) }
    func receipt(_ path: String, _ tap: String) throws {
        let dir = root.appendingPathComponent(path)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: ["source": ["tap": tap], "installed_on_request": true])
        try data.write(to: dir.appendingPathComponent("INSTALL_RECEIPT.json"))
    }
    try receipt("Cellar/jq/1", "homebrew/core")
    #expect(!scan().hasTrashCaveats)
    try receipt("Cellar/gh/1", "automic-vault/isotopes")
    try receipt("Cellar/gh/2", "homebrew/core")
    let found = scan()
    #expect(found.formulae == ["jq"])
    #expect(found.credentialPackages.isEmpty)
    #expect(found.notes.isEmpty)
    #expect(found.hasTrashCaveats)
    #expect(found.migratedRacks(in: ["gh", "jq"]) == ["jq"])
    try fm.removeItem(at: root.appendingPathComponent("Cellar/gh"))
    try receipt("Caskroom/automic-vault/.metadata", "automic-vault/isotopes")
    #expect(scan().notes.isEmpty)
    #expect(scan().hasTrashCaveats)
    try fm.removeItem(at: root.appendingPathComponent("Caskroom"))
    try fm.createDirectory(at: root.appendingPathComponent("Library/Taps/automic-vault/homebrew-isotopes"), withIntermediateDirectories: true)
    #expect(scan().hasTrashCaveats)
}

@Test func onboardingDiscoveryPreservesCustomTapIdentity() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let git = root.appendingPathComponent("Library/Taps/buildkite/homebrew-buildkite/.git")
    try FileManager.default.createDirectory(at: git, withIntermediateDirectories: true)
    let config = git.appendingPathComponent("config")
    try Data("[remote \"origin\"]\n\turl = https://github.com/buildkite/homebrew-buildkite.git\n".utf8).write(to: config)
    for (name, tap) in [("buildkite-agent@3", "buildkite/buildkite"), ("jq", "homebrew/core"), ("custom", "someone/tap"), ("gh", "homebrew/core"), ("awscli", "homebrew/core")] {
        let version = root.appendingPathComponent("Cellar/\(name)/1.0")
        try FileManager.default.createDirectory(at: version, withIntermediateDirectories: true)
        let receipt = try JSONSerialization.data(withJSONObject: ["source": ["tap": tap], "installed_on_request": true])
        try receipt.write(to: version.appendingPathComponent("INSTALL_RECEIPT.json"))
    }
    let bin = root.appendingPathComponent("bin")
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    let gh = bin.appendingPathComponent("gh")
    try Data().write(to: gh)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gh.path)
    let found = OnboardingDiscovery.scan(prefixes: [root.path], paths: [bin.path])
    #expect(found.tools == ["gh"])
    #expect(found.formulae == ["buildkite/buildkite/buildkite-agent@3", "jq"])
    #expect(found.migratedRacks(in: ["buildkite-agent@3", "other/tap/buildkite-agent@3"]).isEmpty)
    #expect(found.migratedRacks(in: ["buildkite/buildkite/buildkite-agent@3"]) == ["buildkite-agent@3"])
    try Data("[remote \"origin\"]\nurl = https://example.com/buildkite/homebrew-buildkite\n".utf8).write(to: config)
    #expect(OnboardingDiscovery.scan(prefixes: [root.path], paths: []).formulae == ["jq"])
    #expect(found.credentialPackages == ["awscli", "gh"])
    #expect(found.notes.count == 1)
    #expect(found.notes.first?.contains("custom") == true)
    #expect(OnboardingDiscovery.scan(prefixes: [], paths: []).tools.isEmpty)
}

@Test func accountDiscoveryIncludesInstalledHardenedToolsAndAliases() throws {
    let bin = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: bin) }
    let names = ["aws", "gh", "az", "doctl", "flyctl", "cloudflare", "gcloud", "firebase", "railway", "hog", "supabase", "vc", "keyring", "jq"]
    for name in names {
        let file = bin.appendingPathComponent(name)
        try Data().write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }
    let installed = OnboardingDiscovery.scan(prefixes: [], paths: [bin.path]).tools
    #expect(Set(installed) == Set(CredentialTool.allCases.filter { $0.packageName != nil }.map(\.rawValue)))
    try FileManager.default.removeItem(at: bin.appendingPathComponent("az"))
    #expect(!OnboardingDiscovery.scan(prefixes: [], paths: [bin.path]).tools.contains("az"))
}

@Test func onboardingMapsOnlyTheOfficialGoogleCloudCaskToGcloud() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    func install(_ token: String, tap: String) throws {
        let metadata = root.appendingPathComponent("Caskroom/\(token)/.metadata")
        try FileManager.default.createDirectory(at: metadata, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["source": ["tap": tap]])
            .write(to: metadata.appendingPathComponent("INSTALL_RECEIPT.json"))
    }
    func scan() -> [String] { OnboardingDiscovery.scan(prefixes: [root.path], paths: []).credentialPackages }
    try install("unrelated", tap: "homebrew/cask")
    try install("gcloud-cli", tap: "custom/tap")
    #expect(scan().isEmpty)
    try install("google-cloud-sdk", tap: "homebrew/cask")
    #expect(scan() == ["gcloud-cli"])
    try install("gcloud-cli", tap: "homebrew/cask")
    #expect(scan() == ["gcloud-cli"])
}

@Test @MainActor func onboardingSheetFitsAndRestoresOptionalStep() throws {
    startTestApplication()
    let suite = "onboarding-layout-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let progress = OnboardingProgress(defaults: defaults)
    for step in OnboardingProgress.Step.allCases where step != .tools {
        progress.step = step
        let wizard = Onboarding(peer: { nil }, install: offlineInstall, enableHelper: {}, defaults: defaults,
                                discovery: .init(tools: ["gh", "aws", "gcloud"], formulae: ["jq"], notes: []),
                                finished: {})
        wizard.window.contentView?.layoutSubtreeIfNeeded()
        let root = wizard.window.contentView!
        let scroll = try #require(root.subviews.compactMap { $0 as? NSScrollView }.first)
        let tour = try #require(root.subviews.compactMap { $0 as? NSHostingView<OnboardingTour> }.first)
        #expect(wizard.window.appearance == nil)
        #expect(!tour.isHidden)
        #expect(scroll.isHidden)
        #expect(tour.frame == root.bounds)
        #expect(root.frame.size == NSSize(width: 820, height: 524))
        #expect(tour.rootView.model.step == step)
        #expect(progress.step == step)
    }
    progress.step = .tools
    let wizard = Onboarding(peer: { nil }, install: offlineInstall, enableHelper: {}, defaults: defaults,
                            discovery: .init(tools: [], formulae: [], notes: []), finished: {})
    #expect(progress.step == .homebrew)
    #expect(wizard.window.title == "IrnBru Onboarding")
}

@Test @MainActor func onboardingButtonsAdvanceAndFinishOrDismiss() throws {
    startTestApplication()
    let suite = "onboarding-buttons-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let progress = OnboardingProgress(defaults: defaults)
    var finished = false
    let wizard = Onboarding(peer: { nil }, install: offlineInstall, enableHelper: {}, defaults: defaults,
                            discovery: .init(tools: [], formulae: [], notes: []), finished: { finished = true })
    wizard.updateHelperControls(status: .enabled, setupComplete: true)
    let footer = try #require(wizard.window.contentView?.subviews.compactMap { $0 as? NSStackView }.first)
    let buttons = footer.arrangedSubviews.compactMap { $0 as? NSButton }
    let next = try #require(buttons.first { $0.title == "Next" })
    let back = try #require(buttons.first { $0.accessibilityLabel() == "Back" })
    #expect(wizard.window.firstResponder !== next)
    #expect(next.keyEquivalent == "\r")
    next.clickForTest()
    #expect(wizard.window.firstResponder !== next)
    #expect(next.keyEquivalent == "\r")
    #expect(progress.step == .paranoia)
    #expect(next.title == "Save & Continue")
    back.clickForTest()
    #expect(progress.step == .welcome)
    progress.step = .homebrew
    next.clickForTest()
    #expect(progress.step == .finish)
    #expect(progress.shouldPresent)
    next.clickForTest()
    #expect(finished)
    #expect(!progress.shouldPresent)
    defaults.set(false, forKey: "onboardingDismissed")
    let dismiss = try #require(wizard.window.contentView?.subviews.compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == "Close setup" })
    dismiss.clickForTest()
    #expect(!progress.shouldPresent)
}

@Test(arguments: Paranoia.allCases)
func onboardingCommandsFollowPreset(_ preset: Paranoia) {
    for command in [OnboardingCommand.list, .buckets, .apps] {
        #expect(command.automatic(for: preset) == (preset != .paranoid))
    }
    for command in [OnboardingCommand.create, .makeBucket, .deploy, .delete, .removeBucket, .destroyApp, .install, .npm, .cargo] {
        #expect(command.automatic(for: preset) == (preset == .yolo))
    }
    #expect(!OnboardingCommand.token.automatic(for: preset))
}

@Test func onboardingCloudExamplesMatchToolPolicies() throws {
    let chain = try AWSProfileChain.parse("", selectedProfile: "default")
    for command in [OnboardingCommand.buckets, .makeBucket, .removeBucket, .apps, .deploy, .destroyApp] {
        let args = command.rawValue.split(separator: " ").dropFirst().map(String.init)
        let classification = command.rawValue.hasPrefix("aws ")
            ? AWSInvocation.classification(args, chain: chain)
            : FlyContext(app: nil, command: command == .destroyApp ? "flyctl apps destroy" : command.rawValue).classify(args)
        #expect(classification == (command == .buckets || command == .apps ? .readOnly : .mutating))
    }
}

@Test(arguments: [false, true], [false, true]) @MainActor
func onboardingWaitsForHelperAfterMigrationDecision(migrate: Bool, relaunch: Bool) async throws {
    startTestApplication()
    let suite = "onboarding-helper-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let progress = OnboardingProgress(defaults: defaults)
    progress.step = .homebrew
    var enabled = 0
    var installs: [String] = []
    let approval = HelperApproval()
    weak var parent: NSWindow?
    func makeWizard() -> Onboarding {
        let wizard = Onboarding(peer: { nil }, install: { names, _ in installs.append(names) },
                                enableHelper: {
                                    enabled += 1
                                    if let parent { approval.present(on: parent, cancel: { Issue.record("Unexpected cancellation") }, retry: {}) }
                                }, defaults: defaults,
                                discovery: .init(tools: [], formulae: ["bash", "tree"], notes: []), finished: {})
        parent = wizard.window
        wizard.updateHelperControls(status: .notRegistered)
        return wizard
    }
    var wizard = makeWizard()
    let buttons = migrationButtons(wizard.window.contentView!)
    let next = try #require(buttons.first { $0.title == "Review Migration…" })
    if migrate {
        next.clickForTest()
        let picker = try #require(wizard.window.attachedSheet)
        #expect(enabled == 0)
        wizard.window.endSheet(picker, returnCode: .alertFirstButtonReturn)
        for _ in 0..<100 where enabled == 0 { try await Task.sleep(for: .milliseconds(10)) }
    } else {
        try #require(buttons.first { $0.title == "Skip" }).clickForTest()
    }
    #expect(enabled == 1)
    #expect(installs.isEmpty)
    wizard.setHelperBusy(true)
    approval.phase = .waiting
    let sheet = try #require(wizard.window.attachedSheet)
    let instructions = try #require(sheet.contentViewController as? NSHostingController<HelperProgressView>)
    wizard.setHelperChecking(true)
    wizard.setHelperBusy(false)
    for _ in 0..<2 {
        wizard.setHelperChecking(true)
        wizard.updateHelperControls(status: .requiresApproval)
        wizard.setHelperChecking(false)
        #expect(wizard.window.attachedSheet === sheet)
        #expect(instructions.rootView.model.phase == .waiting)
        #expect(!next.isEnabled)
    }
    #expect(progress.awaitingHelper?.names == (migrate ? ["bash"] : []))
    if relaunch {
        #expect(installs.isEmpty)
        approval.dismiss()
        wizard = makeWizard()
        wizard.resumeHelperSetup()
        #expect(enabled == 2)
        #expect(wizard.window.attachedSheet === approval.sheet)
    }
    wizard.setHelperChecking(true)
    wizard.updateHelperControls(status: .enabled, setupComplete: false)
    wizard.updateHelperControls(status: .enabled, setupComplete: true)
    #expect(installs.isEmpty)
    #expect(progress.step == .homebrew)
    approval.dismiss()
    wizard.setHelperChecking(false)
    wizard.updateHelperControls(status: .enabled, setupComplete: true)
    #expect(progress.awaitingHelper == nil)
    #expect(progress.step == (migrate ? .homebrew : .finish))
    if migrate && relaunch {
        let picker = try #require(wizard.window.attachedSheet)
        let boxes = migrationButtons(picker.contentView!)
        #expect(boxes.first { $0.title == "bash" }?.state == .on)
        #expect(boxes.first { $0.title == "tree" }?.state == .off)
        #expect(installs.isEmpty)
        wizard.window.endSheet(picker, returnCode: .alertFirstButtonReturn)
        for _ in 0..<100 where installs.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    }
    #expect(installs == (migrate ? ["bash"] : []))
}

@Test(arguments: [false, true]) @MainActor
func onboardingCancelHelperKeepsCurrentStep(atFinish: Bool) throws {
    startTestApplication()
    let suite = "onboarding-cancel-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let progress = OnboardingProgress(defaults: defaults)
    progress.step = atFinish ? .finish : .homebrew
    let step = progress.step
    let approval = HelperApproval()
    weak var current: Onboarding?
    let wizard = Onboarding(peer: { nil }, install: offlineInstall, enableHelper: {
        guard let current else { return }
        approval.present(on: current.window, cancel: { [weak current] in current?.cancelHelperSetup() }, retry: {})
    }, defaults: defaults, discovery: .init(tools: [], formulae: [], notes: []),
       finished: { Issue.record("Finished without the helper") })
    current = wizard
    wizard.updateHelperControls(status: .requiresApproval)
    let next = try #require(migrationButtons(wizard.window.contentView!).first {
        $0.title == (atFinish ? "Enable Helper…" : "Continue")
    })
    for _ in 0..<2 {
        next.clickForTest()
        let view = try #require(approval.sheet?.contentViewController as? NSHostingController<HelperProgressView>)
        view.rootView.cancel()
        #expect(wizard.window.attachedSheet == nil)
        #expect(progress.awaitingHelper == nil)
        #expect(progress.step == step)
        #expect(next.isEnabled)
    }
    wizard.updateHelperControls(status: .enabled, setupComplete: true)
    #expect(progress.step == step)
}

@Test(arguments: [0, 1, 137]) @MainActor
func onboardingMigrationListsPackagesAndUpdatesPrimaryAction(count: Int) throws {
    startTestApplication()
    let suite = "onboarding-count-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let progress = OnboardingProgress(defaults: defaults)
    progress.choices = SetupChoices(.paranoid)
    progress.step = .homebrew
    let names = (0..<count).map { "package-\($0)" }
    let wizard = Onboarding(peer: { nil }, install: offlineInstall, enableHelper: {}, defaults: defaults,
                            discovery: .init(tools: [], formulae: names, notes: ["custom: migrate manually."], homebrewInode: 42), finished: {})
    wizard.updateHelperControls(status: .enabled, setupComplete: true)
    let buttons = migrationButtons(wizard.window.contentView!)
    let choose = try #require(buttons.first { $0.keyEquivalent == "\r" })
    #expect(choose.title == (count > 0 ? "Review Migration…" : "Continue"))
    #expect(buttons.contains { $0.title == "Skip" && !$0.isHidden && $0.keyEquivalent.isEmpty } == (count > 0))
    if count > 0 {
        choose.clickForTest()
        let sheet = try #require(wizard.window.attachedSheet)
        let controls = migrationButtons(sheet.contentView!)
        let cleanup = try #require(controls.compactMap { $0 as? NSPopUpButton }.first)
        #expect(cleanup.itemTitles == ["Do Nothing", "Uninstall Migrated Packages", "Move Homebrew to Trash"])
        #expect(cleanup.titleOfSelectedItem == "Uninstall Migrated Packages")
        let boxes = controls.filter { names.contains($0.title) }
        let table = try #require(migrationTable(sheet.contentView!))
        #expect(table.tableColumns.map(\.title) == ["Package", "Description"])
        sheet.contentView?.layoutSubtreeIfNeeded()
        #expect(table.headerView?.visibleRect.height == 18)
        #expect(table.numberOfRows == count)
        #expect(!boxes.isEmpty)
        #expect(controls.contains { $0.accessibilityLabel() == "Manual migration details" })
        #expect(boxes.allSatisfy { $0.state == .on })
        let bulk = try #require(controls.first { $0.title == "Deselect All" })
        bulk.clickForTest()
        #expect(boxes.allSatisfy { $0.state == .off })
        #expect(controls.first { $0.title == "Migrate 0 Packages" }?.isEnabled == false)
        wizard.window.endSheet(sheet, returnCode: .alertSecondButtonReturn)
    }
    let proceed = try #require(buttons.first { $0.title == (count > 0 ? "Skip" : "Continue") })
    proceed.clickForTest()
    #expect(progress.step == .finish)
}

@Test func onboardingDistinguishesUnrequestedFormulaeFromMissingInstallReasons() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    for (name, json) in [("gettext", #"{"installed_on_request":false}"#), ("unknown", "{}")] {
        let version = root.appendingPathComponent("Cellar/\(name)/1.0")
        try FileManager.default.createDirectory(at: version, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: version.appendingPathComponent("INSTALL_RECEIPT.json"))
    }
    let found = OnboardingDiscovery.scan(prefixes: [root.path], paths: [])
    #expect(found.formulae.isEmpty)
    #expect(found.indirectDependencyCount == 1)
    #expect(found.notes == ["unknown: installation reason unavailable; review manually."])
}

@Test func onboardingSeparatesExplicitPackagesFromSharedDependencies() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    for prefix in ["arm", "intel"] {
        for (name, requested) in [("jq", true), ("oniguruma", false), ("openssl", false)] {
            let version = root.appendingPathComponent("\(prefix)/Cellar/\(name)/1.0")
            try FileManager.default.createDirectory(at: version, withIntermediateDirectories: true)
            let receipt: [String: Any] = ["source": ["tap": "homebrew/core"], "installed_on_request": requested, "installed_as_dependency": true]
            try JSONSerialization.data(withJSONObject: receipt).write(to: version.appendingPathComponent("INSTALL_RECEIPT.json"))
        }
    }
    let found = OnboardingDiscovery.scan(prefixes: [root.appendingPathComponent("arm").path, root.appendingPathComponent("intel").path], paths: [])
    #expect(found.formulae == ["jq"])
    #expect(found.credentialPackages.isEmpty)
    #expect(found.indirectDependencyCount == 2)
    #expect(found.notes.isEmpty)
}

@Test @MainActor func onboardingReportsBlockersAndSupportsCredentialOnlySetup() async throws {
    startTestApplication()
    let suite = "onboarding-migration-review-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let progress = OnboardingProgress(defaults: defaults)
    progress.choices = SetupChoices(.paranoid)
    progress.step = .homebrew
    let wizard = Onboarding(peer: { nil }, install: offlineInstall, enableHelper: {}, defaults: defaults,
                            discovery: .init(tools: ["gh"], formulae: ["poppler", "ripgrep"], notes: [], credentialPackages: ["gh", "gcloud"]), finished: {})
    wizard.updateHelperControls(status: .enabled, setupComplete: true)
    wizard.reviewMigrationFailures(["poppler": "gnupg: unsupported step"])
    let failure = try #require(wizard.window.attachedSheet)
    wizard.window.endSheet(failure, returnCode: .alertSecondButtonReturn)
    try await Task.sleep(for: .milliseconds(100))
    let buttons = migrationButtons(wizard.window.contentView!)
    try #require(buttons.first { $0.title == "Review Migration…" }).clickForTest()
    let packages = try #require(wizard.window.attachedSheet)
    let choices = migrationButtons(packages.contentView!)
    #expect(choices.first { $0.title == "poppler" }?.state == .off)
    #expect(choices.first { $0.title == "ripgrep" }?.state == .on)
    #expect(choices.contains { $0.title == "gh" && $0.state == .on })
    #expect(choices.contains { $0.title == "gcloud" && $0.state == .on })
    try #require(choices.first { $0.title == "ripgrep" }).clickForTest()
    #expect(choices.contains { $0.title == "Migrate 2 Packages" && $0.isEnabled })
    wizard.window.endSheet(packages, returnCode: .alertSecondButtonReturn)
    #expect(progress.step == .homebrew)
}

@Test @MainActor func canceledInstallationReturnsToMigrationChoices() async throws {
    startTestApplication()
    let suite = "onboarding-cancel-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let progress = OnboardingProgress(defaults: defaults)
    progress.step = .homebrew
    var respond: Onboarding.InstallReply?
    let wizard = Onboarding(peer: { nil }, install: { _, reply in respond = reply }, enableHelper: {},
                            defaults: defaults, discovery: .init(tools: [], formulae: ["jq"], notes: [], homebrewInode: 42),
                            trashHomebrew: { _, _ in Issue.record("Canceled migration moved Homebrew"); return false }, finished: {})
    wizard.updateHelperControls(status: .enabled, setupComplete: true)
    let root = try #require(wizard.window.contentView)
    try #require(migrationButtons(root).first { $0.title == "Review Migration…" }).clickForTest()
    let picker = try #require(wizard.window.attachedSheet)
    wizard.window.endSheet(picker, returnCode: .alertFirstButtonReturn)
    try await Task.sleep(for: .milliseconds(100))
    #expect(wizard.migrationProgress.superview != nil)
    let reply = try #require(respond)
    reply(nil, InstallError.canceled.localizedDescription)
    await Task.yield()
    #expect(wizard.migrationProgress.superview == nil)
    #expect(wizard.window.attachedSheet == nil)
    #expect(migrationButtons(root).contains { $0.title == "Review Migration…" && $0.isEnabled })
    try #require(migrationButtons(root).first { $0.title == "Skip" && !$0.isHidden }).clickForTest()
    #expect(progress.step == .finish)
}

@Test func preparationFailureOffersOnlyAffectedSelections() {
    let selected = ["ffmpeg-full", "tree"][...]
    #expect(MigrationCheck.preparationFailures("Affected packages: ffmpeg-full\nlibdeflate: archive failure", requested: selected) == ["ffmpeg-full": "libdeflate: archive failure"])
    #expect(MigrationCheck.preparationFailures("Affected packages: libdeflate\narchive failure", requested: selected) == nil)
}

@Test @MainActor func onboardingMigrationShowsLiveProgressAndStopsAfterDisconnect() throws {
    startTestApplication()
    let suite = "onboarding-progress-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    OnboardingProgress(defaults: defaults).step = .homebrew
    let wizard = Onboarding(peer: { nil }, install: offlineInstall, enableHelper: {}, defaults: defaults,
                            discovery: .init(tools: [], formulae: ["jq"], notes: []), finished: {})
    wizard.updateHelperControls(status: .enabled, setupComplete: true)
    wizard.reportMigrationProgress("Unrelated install")
    #expect(wizard.migrationProgress.log.string.isEmpty)
    wizard.beginMigrationProgress(count: 64)
    let progress = wizard.migrationProgress
    #expect(progress.superview != nil)
    #expect(!progress.activity.isHidden)
    #expect(progress.status.stringValue == "Checking packages and their dependencies…")
    wizard.reportMigrationProgress("Waiting for approval in the separate installation window…")
    wizard.reportMigrationProgress("Downloading jq: 50%")
    wizard.reportMigrationProgress("Verifying prepared packages against your approval…")
    #expect(progress.status.stringValue == "Verifying prepared packages against your approval…")
    #expect(progress.log.string.contains("Downloading jq: 50%"))
    #expect(progress.count.stringValue == "64 packages selected")
    #expect(wizard.window.attachedSheet == nil)
    wizard.disconnected("Connection lost")
    #expect(progress.activity.isHidden)
    #expect(progress.superview == nil)
    wizard.reportMigrationProgress("Stale update")
    #expect(!progress.log.string.contains("Stale update"))
    if let alert = wizard.window.attachedSheet { wizard.window.endSheet(alert) }
}

@Test @MainActor func approvalDurationPickerPreservesKeychainDefaults() {
    startTestApplication()
    let settings = KeychainSettingsView(peer: { nil })
    #expect(!settings.duration.isEnabled)
    #expect(settings.duration.itemTitles == ["1 minute", "2 minutes", "5 minutes", "10 minutes"])
    var saved = KeychainDefaults(syncEnabled: false, accessibleAfterFirstUnlock: false, approvalDuration: .ten, revision: UUID())
    settings.apply(saved)
    #expect(settings.duration.isEnabled)
    #expect(settings.duration.titleOfSelectedItem == "10 minutes")
    settings.duration.selectItem(at: 0)
    saved.approvalDuration = .one
    #expect(settings.configuration == saved)
    saved.rememberApprovals = false
    settings.apply(saved)
    #expect(!settings.duration.isEnabled)
    #expect(settings.configuration == saved)
}

@Test @MainActor func onboardingPresetRequiresSuccessfulSave() throws {
    startTestApplication()
    let suite = "onboarding-settings-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("paranoia", forKey: "onboardingStep")
    let progress = OnboardingProgress(defaults: defaults)
    #expect(progress.step == .paranoia)
    let wizard = Onboarding(peer: { nil }, install: offlineInstall, enableHelper: {}, defaults: defaults,
                            discovery: .init(tools: [], formulae: [], notes: []), finished: {})
    let footer = try #require(wizard.window.contentView?.subviews.compactMap { $0 as? NSStackView }.first)
    let buttons = footer.arrangedSubviews.compactMap { $0 as? NSButton }
    let next = try #require(buttons.first { $0.title == "Save & Continue" })
    next.clickForTest()
    #expect(progress.step == .paranoia)
    #expect(next.isEnabled)
    let error = try #require(wizard.window.attachedSheet)
    wizard.window.endSheet(error)
}


@MainActor private func migrationButtons(_ root: NSView) -> [NSButton] {
    root.subviews.compactMap { $0 as? NSButton } + root.subviews.flatMap { migrationButtons($0) }
}


@MainActor private func migrationTable(_ root: NSView) -> NSTableView? {
    if let table = root as? NSTableView { return table }
    return root.subviews.lazy.compactMap { migrationTable($0) }.first
}

@Test @MainActor func onboardingShowsSelectedHardenedToolCount() {
    let progress = MigrationProgressView()
    progress.begin(count: 2, credentialToolsOnly: true)
    #expect(progress.count.stringValue == "2 packages selected")
    #expect(progress.status.stringValue == "Preparing to install hardened tools…")
    progress.begin(count: 1)
    #expect(progress.count.stringValue == "1 package selected")
}

@Test @MainActor func glossaryHitTestingFollowsWrappedText() throws {
    startTestApplication()
    let label = GlossaryLabel("Verify the Hardened Tool and Verified Launcher.")
    let width = ceil(("Verify the Hardened " as NSString).size(withAttributes: [.font: label.font!]).width) + 5
    let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: width, height: 100),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = label
    window.displayIfNeeded()
    let text = label.stringValue as NSString
    func center(_ word: String) -> NSPoint {
        let rect = label.accessibilityFrame(for: NSRange(location: text.range(of: word).location, length: 1))
        return NSPoint(x: rect.midX, y: rect.midY)
    }
    #expect(center("Hardened").y != center("Tool").y)
    let hardened = try #require(label.entry(at: center("Hardened")))
    #expect(hardened.range == text.range(of: "Hardened Tool"))
    #expect(label.entry(at: center("Tool"))?.range == hardened.range)
    #expect(label.entry(at: center("Verified"))?.range == text.range(of: "Verified Launcher"))
    #expect(label.entry(at: center("Launcher"))?.range == text.range(of: "Verified Launcher"))
    #expect(label.entry(at: center("Verify")) == nil)
    #expect(label.entry(at: center("and")) == nil)

    window.orderFront(nil)
    defer { window.orderOut(nil) }
    func move(to word: String) throws {
        let event = try #require(NSEvent.mouseEvent(with: .mouseMoved, location: window.convertPoint(fromScreen: center(word)),
            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
        label.mouseMoved(with: event)
    }
    try move(to: "Hardened")
    #expect(label.isDefinitionVisible)
    try move(to: "Launcher")
    #expect(label.isDefinitionVisible)
    try move(to: "and")
    #expect(!label.isDefinitionVisible)
}

@Test @MainActor func onboardingTrashesHomebrewOnlyAfterCompleteMigration() async throws {
    startTestApplication()
    let suite = "onboarding-trash-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let progress = OnboardingProgress(defaults: defaults)
    progress.choices = SetupChoices(.paranoid)
    progress.step = .homebrew
    var respond: Onboarding.InstallReply?
    var moves: [UInt64] = []
    let wizard = Onboarding(peer: { nil }, install: { _, reply in respond = reply }, enableHelper: {},
                            defaults: defaults, discovery: .init(tools: [], formulae: ["jq", "tree"], notes: [], homebrewInode: 42),
                            uninstallHomebrew: { _, _, _ in Issue.record("Uninstall was off"); return .init() },
                            trashHomebrew: { inode, _ in moves.append(inode); return true }, finished: {})
    wizard.updateHelperControls(status: .enabled, setupComplete: true)
    let root = try #require(wizard.window.contentView)
    try #require(migrationButtons(root).first { $0.title == "Review Migration…" }).clickForTest()
    let picker = try #require(wizard.window.attachedSheet)
    let controls = migrationButtons(picker.contentView!)
    let cleanup = try #require(controls.compactMap { $0 as? NSPopUpButton }.first)
    #expect(cleanup.titleOfSelectedItem == "Uninstall Migrated Packages")
    cleanup.selectItem(withTitle: "Move Homebrew to Trash")
    cleanup.sendAction(cleanup.action, to: cleanup.target)
    let tree = try #require(controls.first { $0.title == "tree" })
    tree.clickForTest()
    #expect(cleanup.titleOfSelectedItem == "Move Homebrew to Trash")
    tree.clickForTest()
    #expect(cleanup.titleOfSelectedItem == "Move Homebrew to Trash")
    wizard.window.endSheet(picker, returnCode: .alertFirstButtonReturn)
    try await Task.sleep(for: .milliseconds(100))
    let reply = try #require(respond)
    #expect(moves.isEmpty)
    reply("jq\ntree", nil)
    await Task.yield()
    #expect(moves == [42])
    #expect(wizard.showingResults)
    #expect(progress.step == .homebrew)
    let host = try #require(root.subviews.compactMap { $0 as? NSHostingView<OnboardingTour> }.first)
    #expect(host.rootView.model.showingDetails)
    let next = try #require(migrationButtons(root).first { $0.title == "Continue" })
    next.clickForTest()
    #expect(progress.step == .finish)
    #expect(!host.rootView.model.showingDetails)
    #expect(next.title == "Finish")
    let back = try #require(migrationButtons(root).first { $0.title == "Back" })
    back.clickForTest()
    #expect(wizard.showingResults)
    back.clickForTest()
    #expect(progress.step == .homebrew)
    #expect(!wizard.showingResults)
    #expect(next.title == "Continue")
    #expect(moves == [42])
}

@Test @MainActor func unsupportedCasksDoNotFlagSuccessfulMigration() {
    startTestApplication()
    let report = MigrationReportView(installed: ["go"], skipped: ["tree"], failures: [:],
                                     manual: ["ollama-app — unsupported cask", "visual-studio-code — unsupported cask"],
                                     cleanup: [], removed: [])
    #expect(report.tabs.segmentCount == 2)
    #expect(report.tabs.label(forSegment: 0) == "Installed (1)")
    #expect(report.rows.map(\.name) == ["go"])
    #expect(report.tabs.label(forSegment: 1) == "Skipped (3)")
    report.tabs.selectedSegment = 1
    report.tabs.sendAction(report.tabs.action, to: report.tabs.target)
    #expect(report.rows.map(\.name) == ["tree", "ollama-app", "visual-studio-code"])
    #expect(report.rows.last?.detail == "Unsupported cask. Not migrated.")
}

@Test @MainActor func partialMigrationReportsSkippedFailedAndUnsupportedPackages() async throws {
    startTestApplication()
    let suite = "onboarding-partial-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let progress = OnboardingProgress(defaults: defaults)
    progress.choices = SetupChoices(.paranoid)
    progress.step = .homebrew
    var cleaned: [String] = []
    let discovery = OnboardingDiscovery(tools: [], formulae: ["jq", "openai/tools/tart-guest-agent", "tree", "wget"],
                                        notes: ["git-credential-manager — unsupported .pkg cask"], homebrewInode: 42)
    let wizard = Onboarding(peer: { nil }, install: { names, reply in
        #expect(names == "jq\nformula.openai.tools.tart-guest-agent\nwget")
        reply("jq\nformula.openai.tools.tart-guest-agent", "Skipped wget — Download failed")
    }, enableHelper: {}, defaults: defaults, discovery: discovery, uninstallHomebrew: { _, names, _ in
        cleaned = names.sorted()
        return .init(removed: ["jq", "tart-guest-agent"])
    }, trashHomebrew: { _, _ in Issue.record("Partial migration trashed Homebrew"); return false }, finished: {})
    wizard.updateHelperControls(status: .enabled, setupComplete: true)
    let root = try #require(wizard.window.contentView)
    try #require(migrationButtons(root).first { $0.title == "Review Migration…" }).clickForTest()
    let picker = try #require(wizard.window.attachedSheet)
    let cleanup = try #require(migrationButtons(picker.contentView!).compactMap { $0 as? NSPopUpButton }.first)
    #expect(cleanup.titleOfSelectedItem == "Uninstall Migrated Packages")
    let tree = try #require(migrationButtons(picker.contentView!).first { $0.title == "tree" })
    tree.state = .off
    tree.sendAction(tree.action, to: tree.target)
    wizard.window.endSheet(picker, returnCode: .alertFirstButtonReturn)
    for _ in 0..<100 where !wizard.showingResults { try await Task.sleep(for: .milliseconds(10)) }
    #expect(cleaned == ["jq", "openai/tools/tart-guest-agent"])
    #expect(wizard.showingResults)
    let document = try #require(root.subviews.compactMap { $0 as? NSScrollView }.first?.documentView)
    let stack = try #require(document.subviews.first as? NSStackView)
    let report = try #require(stack.arrangedSubviews.compactMap { $0 as? MigrationReportView }.first)
    #expect(report.tabs.label(forSegment: 0) == "Needs attention (1)")
    #expect(report.rows.map(\.name) == ["wget"])
    #expect(report.rows.first?.detail == "Download failed")
    #expect(report.tabs.segmentCount == 4)
    for (index, names) in [(1, ["jq", "openai/tools/tart-guest-agent"]), (2, ["tree", "git-credential-manager"]), (3, ["jq", "tart-guest-agent"])] {
        report.tabs.selectedSegment = index
        report.tabs.sendAction(report.tabs.action, to: report.tabs.target)
        #expect(report.rows.map(\.name) == names)
        #expect(report.table.numberOfRows == names.count)
    }
}

@Test func tapMigrationMatchesWorkerFailuresToQualifiedSelections() {
    let selected = ["jq", "equinix-labs/otel-cli/otel-cli", "openai/tools/tart-guest-agent"]
    #expect(selected.map(MigrationCheck.storeName) == ["jq", "formula.equinix-labs.otel-cli.otel-cli", "formula.openai.tools.tart-guest-agent"])
    #expect(MigrationCheck.preparationFailures("Affected packages: formula.openai.tools.tart-guest-agent\nDownload failed", requested: selected[...]) == [selected[2]: "Download failed"])
    #expect(SandboxedFormula.storeName(for: "openai.tools/tart-guest-agent") == nil)
    #expect(SandboxedFormula.storeName(for: "openai/tools/../gh") == nil)
}

@Test(arguments: [true, false]) @MainActor func migrationRespectsCleanupChoiceEvenWhenUninstallFails(keep: Bool) async throws {
    startTestApplication()
    let suite = "onboarding-uninstall-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let progress = OnboardingProgress(defaults: defaults)
    progress.choices = SetupChoices(.paranoid)
    progress.step = .homebrew
    var removed = Set<String>()
    let wizard = Onboarding(peer: { nil }, install: { names, reply in reply(names, nil) }, enableHelper: {},
        defaults: defaults, discovery: .init(tools: [], formulae: ["tree"], notes: [], homebrewInode: 42),
        uninstallHomebrew: { _, names, _ in
            removed = names
            return .init(notes: ["Couldn’t uninstall tree."], failed: true)
        }, trashHomebrew: { _, _ in Issue.record("Uninstall failure must preserve Homebrew"); return false }, finished: {})
    wizard.updateHelperControls(status: .enabled, setupComplete: true)
    let root = try #require(wizard.window.contentView)
    try #require(migrationButtons(root).first { $0.title == "Review Migration…" }).clickForTest()
    let picker = try #require(wizard.window.attachedSheet)
    let controls = migrationButtons(picker.contentView!)
    let cleanup = try #require(controls.compactMap { $0 as? NSPopUpButton }.first)
    if keep {
        cleanup.selectItem(at: 0)
        cleanup.sendAction(cleanup.action, to: cleanup.target)
    }
    wizard.window.endSheet(picker, returnCode: .alertFirstButtonReturn)
    try await Task.sleep(for: .milliseconds(150))
    #expect(removed == (keep ? [] : ["tree"]))
    #expect(wizard.showingResults)
}

@Test @MainActor func migrationBatchesTapsAndIgnoresLateDecisions() async throws {
    startTestApplication()
    let suite = "onboarding-taps-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let progress = OnboardingProgress(defaults: defaults)
    progress.choices = SetupChoices(.paranoid)
    progress.step = .homebrew
    let names = ["a/tools/widget", "b/tools/widget", "c/utilities/tool"]
    var requests: [String] = []
    var replies: [Onboarding.InstallReply] = []
    var cleaned = Set<String>()
    let wizard = Onboarding(peer: { nil }, install: { name, reply in
        requests.append(name)
        replies.append(reply)
    }, enableHelper: {}, defaults: defaults, discovery: .init(tools: [], formulae: names, notes: [], homebrewInode: 42),
        uninstallHomebrew: { _, installed, _ in cleaned = installed; return .init() },
        trashHomebrew: { _, _ in Issue.record("Skipped packages must keep Homebrew"); return false }, finished: {})
    wizard.updateHelperControls(status: .enabled, setupComplete: true)
    let root = try #require(wizard.window.contentView)
    try #require(migrationButtons(root).first { $0.title == "Review Migration…" }).clickForTest()
    let picker = try #require(wizard.window.attachedSheet)
    wizard.window.endSheet(picker, returnCode: .alertFirstButtonReturn)
    for _ in 0..<100 where replies.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    try #require(requests == [names.map(MigrationCheck.storeName).joined(separator: "\n")])
    #expect(progress.step == .homebrew)
    #expect(cleaned.isEmpty)
    replies[0]("formula.c.utilities.tool", "Skipped formula.a.tools.widget — Unsupported build\nSkipped formula.b.tools.widget — Denied")
    for _ in 0..<100 where !wizard.showingResults { try await Task.sleep(for: .milliseconds(10)) }
    #expect(wizard.showingResults)
    replies[0](requests[0], nil)
    await Task.yield()
    #expect(cleaned == [names[2]])
    let document = try #require(root.subviews.compactMap { $0 as? NSScrollView }.first?.documentView)
    let stack = try #require(document.subviews.first as? NSStackView)
    let report = try #require(stack.arrangedSubviews.compactMap { $0 as? MigrationReportView }.first)
    #expect(report.rows.map(\.name) == Array(names.prefix(2)))
    #expect(report.rows.map(\.detail) == ["Unsupported build", "Denied"])
    report.tabs.selectedSegment = 1
    report.tabs.sendAction(report.tabs.action, to: report.tabs.target)
    #expect(report.rows.map(\.name) == [names[2]])
    try #require(migrationButtons(root).first { $0.title == "Review Remaining Packages…" }).clickForTest()
    let retry = try #require(wizard.window.attachedSheet)
    let titles = migrationButtons(retry.contentView!).map(\.title)
    #expect(titles.contains(names[0]) && titles.contains(names[1]))
    #expect(!titles.contains(names[2]))
    wizard.window.endSheet(retry, returnCode: .alertSecondButtonReturn)
}

@Test @MainActor func credentialMigrationStopsOnFailureAndRetriesOnlyUnfinishedTools() async throws {
    startTestApplication()
    var calls: [[String]] = []
    let review = CredentialMigrationReview(tools: [.aws, .gh, .gcloud, .fly], canImport: { $0 != .gcloud }) { items, remove, reply in
        calls.append(items.map(\.tool))
        #expect(remove)
        reply(calls.count == 1 ? [.init(.kept), .init(.failed, error: "Canceled")] : [.init(.removed), .init(.removed)], nil)
    }
    #expect(review.selected == [.aws, .gh, .fly])
    #expect(calls.isEmpty)
    review.start()
    review.start()
    for _ in 0..<50 where review.busy { try await Task.sleep(for: .milliseconds(10)) }
    #expect(review.retrying && review.stopped && review.selected == [.gh, .fly])
    #expect(calls == [["aws", "gh", "fly"]])
    let heading = try #require(review.views.arrangedSubviews.first as? NSTextField)
    #expect(heading.stringValue == "Import stopped at GitHub CLI")
    let labels = migrationLabels(review.views)
    #expect(labels.contains { $0.stringValue == "Failed" })
    #expect(labels.contains { $0.stringValue == "Not started" })
    #expect(labels.contains { $0.stringValue == "Imported · Originals kept" })
    #expect(labels.contains { $0.stringValue == "AWS CLI" && !$0.isHidden })
    review.start()
    for _ in 0..<50 where review.busy { try await Task.sleep(for: .milliseconds(10)) }
    #expect(calls == [["aws", "gh", "fly"], ["gh", "fly"]])
    #expect(!review.stopped && !heading.stringValue.contains("stopped"))
    #expect(!migrationLabels(review.views).contains { ["Failed", "Not started"].contains($0.stringValue) })
    #expect(!review.busy && review.selected.isEmpty)
}

@MainActor private func migrationLabels(_ root: NSView) -> [NSTextField] {
    root.subviews.compactMap { $0 as? NSTextField } + root.subviews.flatMap { migrationLabels($0) }
}

@Test @MainActor func credentialMigrationCanKeepOriginalsAndCancelBatch() async throws {
    startTestApplication()
    var calls = 0
    let review = CredentialMigrationReview(tools: [.gh, .gcloud], canImport: { _ in true }) { items, remove, reply in
        calls += 1
        #expect(!remove)
        #expect(items.map(\.tool) == ["gh", "gcloud"])
        reply([], "Import canceled.")
    }
    let removal = try #require(migrationButtons(review.views).first { $0.title.hasPrefix("Remove original") })
    #expect(removal.state == .on)
    removal.clickForTest()
    review.start()
    #expect(!removal.isEnabled)
    for _ in 0..<50 where review.busy { try await Task.sleep(for: .milliseconds(10)) }
    #expect(calls == 1)
    #expect(review.selected == [.gh, .gcloud])
    #expect(removal.isEnabled && removal.state == .off)
    #expect(migrationLabels(review.views).filter { $0.stringValue == "Not started" }.count == 2)
}

@Test @MainActor func credentialMigrationDisconnectedDuringReview() {
    startTestApplication()
    let review = CredentialMigrationReview(tools: [.az, .firebase], canImport: { _ in true }) { _, _, _ in }
    review.start()
    review.disconnected()
    #expect(review.stopped && review.retrying && !review.busy)
    let labels = migrationLabels(review.views)
    #expect(labels.contains { $0.stringValue == "Import interrupted" })
    #expect(labels.filter { $0.stringValue == "Check status" }.count == 2)
}

@Test func migrationLoginRequiresSavedAccountEvidence() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let login = MigrationLogin(home: home.path, environment: [:])
    func write(_ path: String, _ text: String) throws {
        let file = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }
    try write(".config/gh/hosts.yml", "github.com:\n    git_protocol: ssh")
    try write(".aws/credentials", "[default]\nregion = us-west-2")
    try write(".railway/config.json", #"{"user":{},"projects":{}}"#)
    #expect(!login.contains(.gh))
    #expect(!login.contains(.aws))
    #expect(!login.contains(.railway))
    try write(".aws/sso/cache/session.json", #"{"accessToken":"fixture"}"#)
    #expect(login.contains(.aws))
    #expect(!login.canImport(.aws))
    try write(".aws/credentials", "[default]\naws_access_key_id = example\naws_secret_access_key = example")
    #expect(login.canImport(.aws))
    try write(".config/gh/hosts.yml", "github.com:\n    user: example")
    try write(".aws/credentials", "[default]\naws_secret_access_key = example")
    try write(".railway/config.json", #"{"user":{"token":"example"}}"#)
    #expect(login.contains(.gh))
    #expect(login.contains(.aws))
    #expect(login.contains(.railway))
}

@Test @MainActor func migrationConfirmsOnlyOmittedLogins() async throws {
    startTestApplication()
    for choice in ["packages", "tools", "Skip"] {
        let suite = "migration-login-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let progress = OnboardingProgress(defaults: defaults)
        progress.step = .homebrew
        let wizard = Onboarding(peer: { nil }, install: { names, reply in reply(names, nil) }, enableHelper: {}, defaults: defaults,
                                discovery: .init(tools: [], formulae: ["tree"], notes: [], credentialPackages: ["gh", "awscli", "flyctl"]),
                                hasLogin: { $0 == .aws }, ssoSignIns: { [] }, canImport: { $0 == .aws }, uninstallHomebrew: { _, names, _ in .init(removed: names) }, finished: {})
        wizard.updateHelperControls(status: .enabled, setupComplete: true)
        let root = try #require(wizard.window.contentView)
        let buttons = migrationButtons(root)
        #expect(!buttons.contains { $0.title.contains("Review Installed") })
        try #require(buttons.first { $0.title == (choice == "Skip" ? "Skip" : "Review Migration…") }).clickForTest()
        if choice != "Skip" {
            let picker = try #require(wizard.window.attachedSheet)
            let boxes = migrationButtons(picker.contentView!)
            if choice == "packages" { try #require(boxes.first { $0.title == "tree" }).clickForTest() }
            for name in ["awscli", "flyctl"] {
                try #require(boxes.first { $0.title == name }).clickForTest()
            }
            wizard.window.endSheet(picker, returnCode: .alertFirstButtonReturn)
            try await Task.sleep(for: .milliseconds(150))
        }
        let warning = try #require(wizard.window.attachedSheet)
        #expect(migrationButtons(warning.contentView!).contains { $0.title == "Include awscli" })
        #expect(progress.step == .homebrew)
        wizard.window.endSheet(warning, returnCode: choice == "packages" ? .alertSecondButtonReturn : .alertFirstButtonReturn)
        try await Task.sleep(for: .milliseconds(150))
        #expect(progress.step == .tools)
        root.layoutSubtreeIfNeeded()
        let controls = migrationButtons(root)
        let run = try #require(controls.first { $0.title == (choice == "packages" ? "Continue" : "Migrate Credentials") })
        #expect(run.enclosingScrollView == nil)
        #expect(run.keyEquivalent == "\r")
        if let aws = controls.first(where: { $0.title == "AWS CLI" }) {
            #expect(aws.state == .on)
            aws.clickForTest()
            #expect(run.title == "Continue" && run.isEnabled)
        }
        let review = controls.compactMap(\.toolTip) + controls.map(\.title)
        #expect(review.contains("Details for GitHub CLI") == (choice != "Skip"))
        #expect(review.contains("AWS CLI") == (choice != "packages"))
        #expect(!review.contains("Details for flyctl"))
    }
}

@Test @MainActor func skippingSignedOutToolsNeedsNoConfirmation() throws {
    startTestApplication()
    let suite = "migration-skip-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let progress = OnboardingProgress(defaults: defaults)
    progress.step = .homebrew
    let wizard = Onboarding(peer: { nil }, install: offlineInstall, enableHelper: {}, defaults: defaults,
                            discovery: .init(tools: ["gh"], formulae: [], notes: [], credentialPackages: ["gh"]),
                            hasLogin: { _ in false }, finished: {})
    wizard.updateHelperControls(status: .enabled, setupComplete: true)
    let buttons = migrationButtons(wizard.window.contentView!)
    try #require(buttons.first { $0.title == "Skip" && !$0.isHidden }).clickForTest()
    #expect(wizard.window.attachedSheet == nil)
    #expect(progress.step == .finish)
}

@Test func onboardingIncludesLinkedCommandsEvenWhenInstalledAsDependencies() throws {
    let fm = FileManager.default
    let prefix = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: prefix) }
    let bin = prefix.appendingPathComponent("bin")
    try fm.createDirectory(at: bin, withIntermediateDirectories: true)
    for name in ["python@3.13", "python@3.14", "mpdecimal", "stripe-isotope"] {
        let keg = prefix.appendingPathComponent("Cellar/\(name)/1")
        try fm.createDirectory(at: keg.appendingPathComponent("bin"), withIntermediateDirectories: true)
        let tap = name == "stripe-isotope" ? "automic-vault/isotopes" : "homebrew/core"
        let receipt: [String: Any] = ["source": ["tap": tap], "installed_on_request": false]
        try JSONSerialization.data(withJSONObject: receipt).write(to: keg.appendingPathComponent("INSTALL_RECEIPT.json"))
        guard name != "mpdecimal" else { continue }
        let command = name.replacingOccurrences(of: "@", with: "")
        let executable = keg.appendingPathComponent("bin/\(command)")
        try Data().write(to: executable)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        try fm.createSymbolicLink(atPath: bin.appendingPathComponent(command).path,
                                  withDestinationPath: "../Cellar/\(name)/1/bin/\(command)")
    }
    let discovery = OnboardingDiscovery.scan(prefixes: [prefix.path], paths: [])
    #expect(discovery.formulae == ["python@3.13", "python@3.14"])
    #expect(discovery.indirectDependencies == ["mpdecimal"])
    #expect(discovery.migratedRacks(in: ["python@3.13"]) == ["python@3.13"])
}

@Test func onboardingOnlyOffersStandaloneDependenciesWithCommands() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    func receipt(_ path: String, _ children: [String], cask: Bool = false) throws {
        let directory = root.appendingPathComponent(path)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let dependencies = children.map { ["full_name": $0] }
        let fields: [String: Any] = ["source": ["tap": cask ? "homebrew/cask" : "homebrew/core"],
                                     "installed_on_request": false,
                                     "runtime_dependencies": cask ? ["formula": dependencies] as Any : dependencies]
        try JSONSerialization.data(withJSONObject: fields).write(to: directory.appendingPathComponent("INSTALL_RECEIPT.json"))
    }
    func file(_ path: String, executable: Bool = true) throws {
        let url = root.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: url)
        try fm.setAttributes([.posixPermissions: executable ? 0o755 : 0o644], ofItemAtPath: url.path)
    }
    try receipt("Cellar/libheif/1", ["libtiff"])
    try file("Cellar/libheif/1/bin/heif-convert")
    try receipt("Cellar/admin/1", [])
    try file("Cellar/admin/1/sbin/admin")
    try receipt("Cellar/simdjson/1", [])
    try file("Cellar/simdjson/1/lib/libsimdjson.dylib")
    try file("Cellar/simdjson/1/bin/README", executable: false)
    try file("Cellar/simdjson/1/bin/subdirectory/helper")
    try file("Cellar/libtiff/1/bin/tiffinfo")
    try file("Cellar/caskdep/1/bin/caskdep")
    try receipt("Cellar/libtiff/1", ["webp"])
    try receipt("Cellar/webp/1", [])
    try receipt("Cellar/caskdep/1", [])
    try receipt("Caskroom/other/.metadata", ["caskdep"], cask: true)
    let scan = OnboardingDiscovery.scan(prefixes: [root.path], paths: [])
    #expect(scan.formulae == ["admin", "libheif"])
    #expect(scan.indirectDependencies == ["libtiff", "webp", "caskdep", "simdjson"])
    #expect(scan.hasTrashCaveats)
}

@Test @MainActor func migrationResultsFitLongListsAndSummarizeBuildFailures() async throws {
    startTestApplication()
    let suite = "migration-results-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let progress = OnboardingProgress(defaults: defaults)
    progress.choices = SetupChoices(.paranoid)
    progress.step = .homebrew
    let installed = ["ack", "actionlint", "caddy", "direnv", "dotenvx/brew/dotenvx", "findutils", "fswatch",
                     "imagemagick", "libtiff", "mxcl/made/git-cryobank", "node", "pandoc", "pnpm", "ripgrep",
                     "rsync", "uv", "webp", "xc", "zig", "zopfli", "gcloud-cli"]
    let discovery = OnboardingDiscovery(tools: [], formulae: installed.dropLast() + ["mxcl/made/cig", "mxcl/made/swift-sh"],
                                        notes: ["ollama-app — unsupported cask", "visual-studio-code — unsupported cask"],
                                        credentialPackages: ["gcloud-cli"], caskOnlyPackages: ["gcloud-cli"],
                                        managedCaskTokens: ["/opt/homebrew": ["gcloud-cli"]], homebrewInode: 42)
    let wizard = Onboarding(peer: { nil }, install: { names, reply in
        #expect(names.components(separatedBy: "\n").contains("gcloud-cli"))
        reply(installed.map(MigrationCheck.storeName).joined(separator: "\n"), """
        Skipped formula.mxcl.made.cig — formula.mxcl.made.cig: sandboxed formula failed (signal: 9 (SIGKILL))
        Skipped formula.mxcl.made.swift-sh — sandboxed formula failed: expected an installed executable
        from /private/var/lib/irnbru/jobs
        """)
    }, enableHelper: {}, defaults: defaults, discovery: discovery, ssoSignIns: { [] }, canImport: { _ in true }, uninstallHomebrew: { source, successful, _ in
        #expect(source.managedCaskTokens["/opt/homebrew"] == ["gcloud-cli"])
        #expect(successful == Set(installed))
        return .init(removed: successful.union(["python@3.14"]))
    }, finished: {})
    wizard.updateHelperControls(status: .enabled, setupComplete: true)
    let root = try #require(wizard.window.contentView)
    try #require(migrationButtons(root).first { $0.title == "Review Migration…" }).clickForTest()
    wizard.window.endSheet(try #require(wizard.window.attachedSheet), returnCode: .alertFirstButtonReturn)
    for _ in 0..<100 where progress.step != .tools { try await Task.sleep(for: .milliseconds(10)) }
    try #require(progress.step == .tools)
    try #require(migrationButtons(root).first { $0.title == "Skip" && !$0.isHidden }).clickForTest()
    for _ in 0..<100 where !wizard.showingResults { try await Task.sleep(for: .milliseconds(10)) }
    root.layoutSubtreeIfNeeded()
    let scroll = try #require(root.subviews.compactMap { $0 as? NSScrollView }.first)
    let document = try #require(scroll.documentView)
    let stack = try #require(document.subviews.first as? NSStackView)
    let report = try #require(stack.arrangedSubviews.compactMap { $0 as? MigrationReportView }.first)
    #expect(report.rows.map(\.name) == ["mxcl/made/cig", "mxcl/made/swift-sh"])
    #expect(report.rows.allSatisfy { !$0.detail.contains("SIGKILL") && !$0.detail.contains("/private/") })
    #expect(report.tabs.label(forSegment: 1) == "Installed (21)")
    #expect(report.table.rect(ofRow: 0).height >= 48)
    #expect(report.table.rect(ofRow: 1).maxY <= report.table.visibleRect.height)
    #expect(document.frame.width <= scroll.frame.width)
    if let path = ProcessInfo.processInfo.environment["IRNBRU_MIGRATION_PREVIEW"] {
        try await Task.sleep(for: .milliseconds(250))
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        root.layoutSubtreeIfNeeded()
        let image = try #require(root.bitmapImageRepForCachingDisplay(in: root.bounds))
        root.cacheDisplay(in: root.bounds, to: image)
        try image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
    report.tabs.selectedSegment = 1
    report.tabs.sendAction(report.tabs.action, to: report.tabs.target)
    #expect(report.rows.first?.name == "gcloud-cli")
    #expect(report.rows.first?.detail == "Hardened tool · /opt/bru/bin/gcloud")
    report.tabs.selectedSegment = 2
    report.tabs.sendAction(report.tabs.action, to: report.tabs.target)
    #expect(report.rows.map(\.name) == ["ollama-app", "visual-studio-code"])
    report.tabs.selectedSegment = 3
    report.tabs.sendAction(report.tabs.action, to: report.tabs.target)
    #expect(report.rows.contains { $0.name == "gcloud-cli" && $0.detail == "Removed from Homebrew" })
    #expect(report.rows.contains { $0.name == "python@3.14" && $0.detail == "Removed from Homebrew" })
}

@Test func onboardingDialGivesAgentsMoreFreedomClockwise() {
    #expect(Paranoia.allCases == [.paranoid, .sensible, .yolo])
    #expect(Paranoia.allCases.map(\.angle) == [-60, 0, 60])
    for preset in Paranoia.allCases {
        #expect(Paranoia.preset(at: preset.angle) == preset)
    }
}

@Test @MainActor func onboardingDialResetsOverridesOnlyWhenChangingPreset() {
    let model = SetupModel()
    #expect(model.choices.preset == .sensible)
    #expect(model.choices.touchID && model.choices.settings.approvalDuration == .five)
    for name in ["bash", "zsh", "fish", "python@3.13", "perl", "lua", "php@8.3", "make", "tmux", "direnv"] {
        #expect(Paranoia.sensible.recommends(name))
        #expect(!Paranoia.yolo.recommends(name))
    }
    #expect(!Paranoia.sensible.recommends("custom/tap/bash"))
    #expect(!Paranoia.sensible.recommends("tree"))
    model.choices.settings.syncEnabled = false
    model.select(.sensible)
    #expect(!model.choices.settings.syncEnabled)
    model.select(.paranoid)
    #expect(model.choices.touchID && !model.choices.settings.rememberApprovals)
    #expect(!model.choices.settings.accessibleAfterFirstUnlock && !model.choices.settings.syncEnabled)
    #expect(Paranoia.paranoid.recommends("tree"))
    model.choices.touchID = false
    model.select(.yolo)
    #expect(!model.choices.touchID)
    #expect(model.choices.settings.accessibleAfterFirstUnlock && model.choices.settings.syncEnabled)
    #expect(model.choices.settings.rememberApprovals && model.choices.settings.approvalDuration == .ten)
    #expect(!Paranoia.yolo.recommends("python"))
}

@Test @MainActor func onboardingYOLOPreselectsOnlyHardenedToolsAndCleansUpSuccessfulInstalls() async throws {
    startTestApplication()
    let suite = "onboarding-yolo-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let progress = OnboardingProgress(defaults: defaults)
    progress.choices = SetupChoices(.yolo)
    progress.step = .homebrew
    var cleaned = Set<String>()
    let wizard = Onboarding(peer: { nil }, install: { names, reply in
        #expect(Set(names.split(separator: "\n")) == ["gh", "awscli"])
        reply("gh", "Skipped awscli — Download failed")
    }, enableHelper: {}, defaults: defaults,
        discovery: .init(tools: [], formulae: ["git"], notes: [], credentialPackages: ["gh", "awscli"], homebrewInode: 42),
        hasLogin: { _ in false }, ssoSignIns: { [] }, canImport: { _ in false }, uninstallHomebrew: { _, installed, _ in
            cleaned = installed
            return .init(removed: installed)
        }, trashHomebrew: { _, _ in Issue.record("YOLO should keep Homebrew"); return false }, finished: {})
    wizard.updateHelperControls(status: .enabled, setupComplete: true)
    let root = try #require(wizard.window.contentView)
    let primary = try #require(migrationButtons(root).first { $0.title == "Review Migration…" })
    #expect(primary.keyEquivalent == "\r")
    primary.clickForTest()
    let picker = try #require(wizard.window.attachedSheet)
    let table = try #require(migrationTable(picker.contentView!))
    let titles = (0..<table.numberOfRows).compactMap { row in
        (table.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSButton)?.title
    }
    #expect(titles == ["awscli", "gh", "git"])
    let controls = migrationButtons(picker.contentView!)
    let cleanup = try #require(controls.compactMap { $0 as? NSPopUpButton }.first)
    #expect(cleanup.titleOfSelectedItem == "Uninstall Migrated Packages")
    let git = try #require(controls.first { $0.title == "git" })
    #expect(git.state == .off && git.isEnabled)
    #expect(cleanup.itemTitles.contains("Move Homebrew to Trash"))
    git.clickForTest()
    #expect(controls.contains { $0.title == "Migrate 3 Packages" })
    git.clickForTest()
    wizard.window.endSheet(picker, returnCode: .alertFirstButtonReturn)
    for _ in 0..<100 where progress.step != .tools { try await Task.sleep(for: .milliseconds(10)) }
    #expect(progress.step == .tools)
    #expect(!migrationButtons(root).contains { $0.title == "AWS CLI" })
    try #require(migrationButtons(root).first { $0.title == "Continue" && !$0.isHidden }).clickForTest()
    for _ in 0..<100 where !wizard.showingResults { try await Task.sleep(for: .milliseconds(10)) }
    #expect(wizard.showingResults)
    #expect(cleaned == ["gh"])
}

@Test(arguments: Paranoia.allCases) @MainActor func onboardingGatePresetMatchesGeneralSettings(_ preset: Paranoia) throws {
    startTestApplication()
    let choices = SetupChoices(preset)
    let settings = KeychainSettingsView(peer: { nil })
    settings.apply(try JSONDecoder().decode(KeychainDefaults.self, from: JSONEncoder().encode(choices.settings)))
    #expect(settings.gatePreset.titleOfSelectedItem == preset.rawValue)
    #expect(settings.configuration == choices.settings)
    #expect(choices.settings.rememberApprovals == (preset != .paranoid))
    settings.gatePreset.selectItem(withTitle: Paranoia.paranoid.rawValue)
    var expected = choices.settings
    expected.gatePreset = .paranoid
    #expect(settings.configuration == expected)
}

@Test func onboardingTrashReviewRejectsNewCaveatsAndPackages() {
    let reviewed = OnboardingDiscovery(tools: [], formulae: ["bash", "tree"], notes: ["editor — unsupported cask"], homebrewInode: 42)
    let warning = reviewed.trashWarning(migrated: ["bash"], loginShell: "/opt/homebrew/bin/bash")
    #expect(warning?.contains("tree") == true)
    #expect(warning?.contains("editor") == true)
    #expect(warning?.contains("login shell") == true)
    #expect(reviewed.coversTrashReview(.init(tools: [], formulae: ["tree"], notes: [], homebrewInode: 42)))
    #expect(!reviewed.coversTrashReview(.init(tools: [], formulae: ["git"], notes: [], homebrewInode: 42)))
    #expect(!reviewed.coversTrashReview(.init(tools: [], formulae: [], notes: ["new — unsupported cask"], homebrewInode: 42)))
    #expect(!reviewed.coversTrashReview(.init(tools: [], formulae: [], notes: [], homebrewInode: 43)))
}

@Test(arguments: [false, true]) @MainActor
func onboardingConfirmsHomebrewTrashWithCaveats(approve: Bool) async throws {
    startTestApplication()
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    OnboardingProgress(defaults: defaults).step = .homebrew
    var moved = false
    let wizard = Onboarding(peer: { nil }, install: { names, reply in
        #expect(names == "bash")
        reply(names, nil)
    }, enableHelper: {}, defaults: defaults, discovery: .init(tools: [], formulae: ["bash", "tree"],
        notes: ["editor — unsupported cask"], homebrewInode: 42),
        uninstallHomebrew: { _, _, _ in .init() },
        trashHomebrew: { inode, _ in
            #expect(inode == 42)
            moved = true
            return true
        }, finished: {})
    wizard.updateHelperControls(status: .enabled, setupComplete: true)
    let window = wizard.window
    try #require(migrationButtons(window.contentView!).first { $0.title == "Review Migration…" }).clickForTest()
    let picker = try #require(window.attachedSheet)
    let cleanup = try #require(migrationButtons(picker.contentView!).compactMap { $0 as? NSPopUpButton }.first)
    cleanup.selectItem(withTitle: "Move Homebrew to Trash")
    cleanup.sendAction(cleanup.action, to: cleanup.target)
    window.endSheet(picker, returnCode: .alertFirstButtonReturn)
    for _ in 0..<100 where window.attachedSheet == nil || window.attachedSheet === picker {
        try await Task.sleep(for: .milliseconds(10))
    }
    let warning = try #require(window.attachedSheet)
    #expect(!moved)
    let buttons = migrationButtons(warning.contentView!)
    #expect(warning.defaultButtonCell?.title == "Keep Homebrew")
    #expect(buttons.contains { $0.title == "Move to Trash" && $0.keyEquivalent.isEmpty })
    window.endSheet(warning, returnCode: approve ? .alertSecondButtonReturn : .alertFirstButtonReturn)
    for _ in 0..<100 where !wizard.showingResults { try await Task.sleep(for: .milliseconds(10)) }
    #expect(wizard.showingResults)
    #expect(moved == approve)
}

@Test(arguments: [3, 6, 7]) @MainActor func credentialListFitsReview(count: Int) throws {
    startTestApplication()
    let packages: [ManagedPackage] = [.aws, .gh, .gcloud, .fly, .railway, .az, .cf]
    let review = CredentialMigrationReview(tools: Array(packages.prefix(count)), canImport: { _ in true }) { _, _, _ in
        Issue.record("Rendering must not trigger import")
    }
    #expect(review.selected == Array(packages.prefix(count)))
    let view = review.views
    view.widthAnchor.constraint(equalToConstant: 692).isActive = true
    view.setFrameSize(view.fittingSize)
    view.layoutSubtreeIfNeeded()
    #expect(view.frame.height < 350)
    let first = try #require(migrationButtons(view).first { $0.title == "AWS CLI" })
    #expect((first.enclosingScrollView != nil) == (count > 4))
    let removal = try #require(migrationButtons(view).first { $0.title.hasPrefix("Remove original") })
    #expect(removal.convert(removal.bounds, to: view).minX >= 14)
    #expect(!migrationLabels(view).contains { $0.stringValue.contains("review them together") })
    #expect(first.visibleRect.height > 10)
    if let scroll = first.enclosingScrollView {
        #expect((scroll.documentView!.frame.height > scroll.contentSize.height) == (count > 6))
    }
}

@Test @MainActor func credentialMigrationResultsFillReview() async throws {
    startTestApplication()
    let review = CredentialMigrationReview(tools: [.aws, .gh, .gcloud, .fly, .railway, .az, .cf, .hog],
                                           canImport: { _ in true }) { items, _, reply in
        reply(items.map { _ in .init(.removed) }, nil)
    }
    let view = review.views
    view.widthAnchor.constraint(equalToConstant: 692).isActive = true
    let scroll = try #require(migrationButtons(view).first { $0.title == "AWS CLI" }?.enclosingScrollView)
    review.start()
    for _ in 0..<50 where review.busy { try await Task.sleep(for: .milliseconds(10)) }
    view.setFrameSize(view.fittingSize)
    view.layoutSubtreeIfNeeded()
    #expect(!review.busy && review.selected.isEmpty)
    #expect(view.arrangedSubviews.filter { !$0.isHidden }.count == 1)
    #expect(scroll.contentSize.height >= 360)
    #expect(view.frame.height <= 366)
}

@Test @MainActor func credentialMigrationGroupsAWSSSOAndRetriesOnlyFailedSession() async throws {
    startTestApplication()
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let directory = home.appendingPathComponent(".aws")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    let login = MigrationLogin(home: home.path, environment: [:])
    #expect(login.ssoSignIns().isEmpty)
    let config = """
    [profile work]
    sso_session = company
    sso_account_id = 123456789012
    sso_role_name = Developer
    [profile admin]
    sso_session = company
    sso_account_id = 234567890123
    sso_role_name = Admin
    [profile staging]
    sso_session = test
    sso_account_id = 345678901234
    sso_role_name = Developer
    [profile broken]
    sso_session = missing
    [sso-session company]
    sso_start_url = https://company.awsapps.com/start
    sso_region = us-east-1
    [sso-session test]
    sso_start_url = https://test.awsapps.com/start
    sso_region = us-east-1
    """
    try config.write(to: directory.appendingPathComponent("config"), atomically: true, encoding: .utf8)
    let sessions = login.ssoSignIns()
    #expect(sessions.map(\.session) == ["company", "test"])
    #expect(sessions.first?.sharedProfiles == ["work"])
    let onlySSO = CredentialMigrationReview(tools: [.aws], canImport: login.canImport, signIns: sessions) { _, _, _ in
        Issue.record("No access keys")
    }
    #expect(onlySSO.selected == [.aws, .aws])
    var calls: [String] = []
    let review = CredentialMigrationReview(tools: [.aws], canImport: { _ in true }, signIns: sessions) { items, _, reply in
        calls += items.map { $0.profile ?? $0.tool }
        reply(calls.count == 3 ? [.init(.kept), .init(.signInOnFirstUse), .init(.failed, error: "Canceled")] : [.init(.kept)], nil)
    }
    #expect(calls.isEmpty)
    review.start()
    for _ in 0..<50 where review.busy { try await Task.sleep(for: .milliseconds(10)) }
    #expect(review.retrying && review.selected == [.aws])
    review.start()
    for _ in 0..<50 where review.busy { try await Task.sleep(for: .milliseconds(10)) }
    #expect(migrationLabels(review.views).contains { $0.stringValue.hasPrefix("Sign in on first use") })
    #expect(calls == ["aws", "admin", "staging", "staging"])
    #expect(!review.busy && review.selected.isEmpty)
}

@Test @MainActor func credentialMigrationCleanupWarningKeepsImportAndContinues() async throws {
    startTestApplication()
    var calls: [ManagedPackage] = []
    let review = CredentialMigrationReview(tools: [.gh, .gcloud], canImport: { _ in true }) { items, _, reply in
        calls += items.compactMap { ManagedPackage(rawValue: $0.tool) }
        reply([.init(.removed, warning: "Original Keychain items remain."), .init(.removed)], nil)
    }
    review.start()
    for _ in 0..<100 where review.busy { try await Task.sleep(for: .milliseconds(10)) }
    #expect(calls == [.gh, .gcloud])
    #expect(!review.busy && !review.retrying && review.selected.isEmpty)
    let github = try #require(migrationButtons(review.views).first { $0.title == "GitHub CLI" })
    #expect(github.accessibilityHelp()?.contains("Original Keychain items remain.") == true)
    #expect(migrationLabels(review.views).contains { $0.stringValue == "Imported · Review cleanup" })
}

@Test func migrationRecognizesCloudStoresWithoutReadingKeychainValues() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    var login = MigrationLogin(home: root.path, hasSupabaseItem: { false }, environment: [:])
    #expect(!login.contains(.supabase))
    login.hasSupabaseItem = { true }
    #expect(login.canImport(.supabase))
    login.environment["SUPABASE_HOME"] = "/other"
    #expect(!login.canImport(.supabase))
    for (tool, path, json, override) in [
        (ManagedPackage.firebase, ".config/configstore/firebase-tools.json", #"{"tokens":{"refresh_token":"test"}}"#, "XDG_CONFIG_HOME"),
        (.vercel, "Library/Application Support/com.vercel.cli/auth.json", #"{"token":"test"}"#, "XDG_DATA_HOME")
    ] {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(json.utf8).write(to: url)
        #expect(login.canImport(tool))
        login.environment[override] = "/other"
        #expect(!login.canImport(tool))
        login.environment[override] = nil
    }
    for (tool, path, text) in [
        (ManagedPackage.az, ".azure/msal_token_cache.json", #"{"Account":{"entry":{"home_account_id":"test"}}}"#),
        (.cf, "Library/Preferences/cloudflare/config/default.enc", "fixture"),
        (.hog, "Library/Application Support/hog/settings.json", #"{"logins":{"host":{"42":{"loginId":"example"}}}}"#)
    ] {
        let file = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        #expect(!login.contains(tool))
        try Data(text.utf8).write(to: file)
        #expect(login.contains(tool))
        #expect(!login.canImport(tool))
    }
    let cloudflare = root.appendingPathComponent("Library/Preferences/cloudflare/config/default.enc")
    try Data(#"{"v":1,"alg":"AES-256-GCM","iv":"nonce","tag":"tag","ciphertext":"encrypted"}"#.utf8).write(to: cloudflare)
    #expect(login.canImport(.cf))
    login.environment["XDG_CONFIG_HOME"] = "/other"
    #expect(!login.canImport(.cf))
    login.environment["XDG_CONFIG_HOME"] = nil
    let plaintext = cloudflare.deletingPathExtension().appendingPathExtension("json")
    try Data(#"{"oauth_token":"duplicate"}"#.utf8).write(to: plaintext)
    #expect(!login.canImport(.cf))
}

@Test func onboardingDiscoveryMatchesOfficialPostHogAndCasks() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    func write(_ path: String, _ text: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
    for name in ["vercel", "azure-cli"] {
        try write("Caskroom/\(name)/.metadata/INSTALL_RECEIPT.json", #"{"source":{"tap":"homebrew/cask"}}"#)
    }
    let config = "Library/Taps/posthog/homebrew-tap/.git/config"
    try write("Cellar/hog/1/INSTALL_RECEIPT.json", #"{"source":{"tap":"posthog/tap"},"installed_on_request":true}"#)
    try write(config, "[remote \"origin\"]\nurl = https://github.com/posthog/homebrew-tap.git")
    let found = OnboardingDiscovery.scan(prefixes: [root.path], paths: [])
    #expect(found.credentialPackages == ["azure-cli", "hog", "vercel"])
    #expect(found.migratedRacks(in: Set(found.credentialPackages)) == ["hog"])
    #expect(found.selectedCasks(prefix: root.path, installed: ["vercel"]) == ["vercel"])
    try write(config, "[remote \"origin\"]\nurl = https://example.org/posthog/homebrew-tap")
    #expect(!OnboardingDiscovery.scan(prefixes: [root.path], paths: []).credentialPackages.contains("hog"))
}
